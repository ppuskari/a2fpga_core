"""A5 Windows audio capture relay: one explicitly authorized source per sink.
Wire: TCP 48724, AXB1 source OPEN 0x12 + IPv4 sink + FORMAT, ACK id,
then 0x13 PCM blocks (1024 bytes, sequence 2 onward, CRC32).
A2FPGA receives ordinary radio OPEN/PCM on 48722, unchanged firmware.
"""
import argparse
import collections
import queue
import secrets
import socket
import struct
import threading
import time
import zlib
import a2xbus_radio as pcm

SOURCE_OPEN,SOURCE_PCM=0x12,0x13
CAPTURE_STATUS=0x34
CAPTURE_INFO=struct.Struct('!IBHHIIII')
PERIOD=256/44100
SILENCE=bytes(pcm.BLOCK)
CLIENT_PREFILL=6
CLIENT_LIMIT=48
CAPTURE_PORT=48724
FORMAT=pcm.FORMAT.pack(44100,2,16,1,0)
PREFILL=12
MAX_BLOCKS=48  # 279 ms, drop oldest under backpressure

class QueueRate:
    """Conservative sink-clock servo; freeze after loss, bounded slew.
    Does not correct capture-device clock separately or resample samples.
    """
    def __init__(self):self.ppm=0.0;self.last_drops=None;self.hold=0
    def update(self,depth,drops,playing):
        if not playing:
            self.ppm=0.0;self.last_drops=None;self.hold=0;return self.ppm
        if self.last_drops is None or drops!=self.last_drops:
            self.last_drops=drops;self.hold=4
        if self.hold:
            self.hold-=1;return self.ppm
        target=max(-300.0,min(300.0,(24-depth)*12.0))
        self.ppm+=max(-20.0,min(20.0,target-self.ppm))
        return self.ppm

class Source:
    def __init__(self,owner,sink,sid):
        self.owner,self.sink,self.sid=owner,sink,sid
        self.blocks=collections.deque()
        self.cv=threading.Condition()
        self.closed=False;self.dropped=0;self.received=0
        self.started=False;self.ever_started=False;self.high=0
        self.startup_drops=0;self.active_drops=0;self.delivered=0
    def put(self,data):
        with self.cv:
            if self.closed:return
            if len(self.blocks)>=MAX_BLOCKS:
                self.blocks.popleft();self.dropped+=1
                if self.ever_started:self.active_drops+=1
                else:self.startup_drops+=1
            self.blocks.append(data);self.received+=1
            self.high=max(self.high,len(self.blocks));self.cv.notify_all()
    def sent(self):
        with self.cv:
            self.started=True;self.ever_started=True;self.delivered+=1
    def sink_end(self):
        with self.cv:self.started=False
    def snapshot(self):
        with self.cv:
            return (self.sid,int(self.started),len(self.blocks),self.high,self.received,
                    self.startup_drops,self.active_drops,self.delivered)
    def report(self):
        sid,playing,depth,high,received,startup,active,delivered=self.snapshot()
        print(f"AXCAP STAT {self.sink} ID={sid:08X} PLAY={playing} Q={depth}/{MAX_BLOCKS} HIGH={high} RX={received} TX={delivered} STARTDROP={startup} ACTDROP={active}",flush=True)
    def take(self,timeout=3,prefill=1):
        with self.cv:
            deadline=time.monotonic()+timeout
            while len(self.blocks)<prefill and not self.closed:
                remain=deadline-time.monotonic()
                if remain<=0:raise TimeoutError("capture source stalled")
                self.cv.wait(remain)
            if self.closed:raise EOFError("capture source stopped")
            return self.blocks.popleft()
    def close(self):
        with self.cv:self.closed=True;self.blocks.clear();self.cv.notify_all()

def recv_frame(conn,op,seq,length):
    h=pcm.recv_exact(conn,pcm.HEADER.size)
    magic,ver,actual,flags,ident,n,crc=pcm.HEADER.unpack(h)
    if (magic,ver,actual,flags,ident,n)!=(b"AXB1",1,op,0,seq,length):
        raise ValueError("invalid capture frame")
    data=pcm.recv_exact(conn,n)
    if zlib.crc32(data)&0xffffffff!=crc:raise ValueError("capture CRC mismatch")
    return data

def ingest(conn,peer,state):
    source=None;queued=False;started=time.monotonic()
    try:
        with conn:
            conn.settimeout(5)
            data=recv_frame(conn,SOURCE_OPEN,1,12)
            sink=socket.inet_ntoa(data[:4])
            if data[4:]!=FORMAT:raise ValueError("capture requires 44100 stereo S16LE")
            if (peer,sink) not in state.routes:raise ValueError("capture route not authorized")
            with state.lock:
                if sink in state.sources:raise ValueError("sink already has capture source")
                sid=0x3f000000|secrets.randbits(24)
                while sid in state.catalog or any(x.sid==sid for x in state.sources.values()):
                    sid=0x3f000000|secrets.randbits(24)
                source=Source(peer,sink,sid);state.sources[sink]=source
            conn.sendall(pcm.packet(SOURCE_OPEN,1,struct.pack("!I",sid)))
            print(f"AXCAP OPEN {peer} -> {sink} ID={sid:08X}",flush=True)
            seq=2
            while True:
                block=recv_frame(conn,SOURCE_PCM,seq,pcm.BLOCK)
                seq=(seq+1)&0xffffffff
                source.put(block)
                if not queued and source.received>=PREFILL:
                    with state.lock:
                        ident=secrets.randbits(32) or 1
                        state.pending[sink]=(ident,1,sid,time.monotonic()+15)
                    queued=True
                    print(f"AXCAP ROUTE {sink} ID={sid:08X} PRIME_MS={(time.monotonic()-started)*1000:.1f}",flush=True)
    except (OSError,ValueError,EOFError) as exc:
        print(f"AXCAP END {peer}: {exc}",flush=True)
    finally:
        if source:
            source.close()
            with state.lock:
                if state.sources.get(source.sink) is source:
                    del state.sources[source.sink]
                    p=state.pending.get(source.sink)
                    if p and p[2]==source.sid:state.pending.pop(source.sink,None)
                    if state.selected.get(source.sink)==source.sid:
                        state.selected[source.sink]=state.default
                        # Do not overwrite a newer radio request.
                        if source.sink not in state.pending:
                            state.pending[source.sink]=(secrets.randbits(32) or 1,2,0,time.monotonic()+15)
            source.report()
            print(f"AXCAP CLOSE {source.sink} BLOCKS={source.received} DROP={source.dropped}",flush=True)

def serve_ingest(listener,state,allowed,limit=4):
    slots=threading.BoundedSemaphore(limit)
    def run(conn,peer):
        try:ingest(conn,peer,state)
        finally:slots.release()
    while True:
        try:conn,(peer,_)=listener.accept()
        except OSError:return
        if peer not in allowed or not slots.acquire(False):conn.close();continue
        try:threading.Thread(target=run,args=(conn,peer),daemon=True).start()
        except RuntimeError:conn.close();slots.release()

def serve_sink(conn,peer,source,timing=False):
    started=time.monotonic()
    conn.settimeout(5)
    conn.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
    conn.setsockopt(socket.SOL_SOCKET,socket.SO_SNDBUF,16384)
    if pcm.recv_exact(conn,pcm.HEADER.size)!=pcm.packet(pcm.OPEN,1,flags=0):raise ValueError("invalid capture sink OPEN")
    meter=pcm.DeliveryTiming(peer,"capture") if timing else None
    t=time.monotonic_ns() if meter else 0
    data=source.take(prefill=PREFILL)
    read_ns=time.monotonic_ns()-t if meter else 0
    conn.sendall(pcm.packet(pcm.OPEN,1,FORMAT))
    seq=2
    last_report=time.monotonic()
    print(f"AXCAP PLAY {peer} ID={source.sid:08X} SINK_OPEN_MS={(time.monotonic()-started)*1000:.1f}",flush=True)
    try:
        while True:
            t=time.monotonic_ns() if meter else 0
            conn.sendall(pcm.packet(pcm.PCM,seq,data))
            source.sent()
            if time.monotonic()-last_report>=30:
                source.report();last_report=time.monotonic()
            if meter:
                end=time.monotonic_ns();meter.record(seq,read_ns,end-t,end)
            seq=(seq+1)&0xffffffff
            t=time.monotonic_ns() if meter else 0
            data=source.take()
            read_ns=time.monotonic_ns()-t if meter else 0
    finally:
        source.sink_end();source.report()
        if meter:meter.report()

def devices():
    import sounddevice as sd
    result=[]
    for i,d in enumerate(sd.query_devices()):
        if d["max_input_channels"]:
            result.append(("input:"+str(i),str(d["name"]),int(d["default_samplerate"])))
    try:
        import pyaudiowpatch as pa
        with pa.PyAudio() as p:
            for d in p.get_loopback_device_info_generator():
                result.append(("loopback:"+str(d["index"]),str(d["name"]),int(d["defaultSampleRate"])))
    except ImportError:pass
    return result

def capture_blocks(device,stop):
    """Callback input; a silent endpoint cannot block shutdown or transmission."""
    import numpy as np
    import soxr
    from contextlib import ExitStack
    kind,index=device.split(":",1);index=int(index)
    raw=queue.Queue(maxsize=16)
    def enqueue(data):
        if stop.is_set():return
        try:raw.put_nowait(bytes(data))
        except queue.Full:
            try:raw.get_nowait()
            except queue.Empty:pass
            try:raw.put_nowait(bytes(data))
            except queue.Full:pass
    with ExitStack() as stack:
        if kind=="loopback":
            import pyaudiowpatch as pa
            p=stack.enter_context(pa.PyAudio())
            d=p.get_device_info_by_index(index)
            if not d.get("isLoopbackDevice"):raise ValueError("not a WASAPI loopback device")
            rate=int(d["defaultSampleRate"]);channels=int(d["maxInputChannels"])
            def callback(data,count,timing,status):
                if data:enqueue(data)
                return (None,pa.paComplete if stop.is_set() else pa.paContinue)
            stream=p.open(format=pa.paInt16,channels=channels,rate=rate,input=True,input_device_index=index,
                          frames_per_buffer=512,stream_callback=callback,start=False)
            stack.callback(stream.close);stream.start_stream()
        elif kind=="input":
            import sounddevice as sd
            d=sd.query_devices(index,"input")
            rate=int(d["default_samplerate"]);channels=min(2,int(d["max_input_channels"]))
            def callback(data,count,timing,status):enqueue(data)
            stream=stack.enter_context(sd.RawInputStream(device=index,channels=channels,samplerate=rate,
                         dtype="int16",blocksize=512,callback=callback))
        else:raise ValueError("invalid capture device")
        if channels<1:raise ValueError("capture device has no channels")
        resampler=soxr.ResampleStream(rate,44100,2,dtype="int16",quality="HQ") if rate!=44100 else None
        buf=bytearray()
        while not stop.is_set():
            try:data=raw.get(timeout=.1)
            except queue.Empty:
                active=stream.is_active() if kind=="loopback" else stream.active
                if not active and not stop.is_set():raise OSError("capture device stopped")
                continue
            samples=np.frombuffer(data,dtype="<i2").reshape(-1,channels)
            stereo=np.ascontiguousarray(samples[:,:2] if channels>1 else np.repeat(samples,2,axis=1))
            if resampler:stereo=resampler.resample_chunk(stereo,last=False)
            buf.extend(stereo.astype("<i2",copy=False).tobytes())
            while len(buf)>=pcm.BLOCK:
                if stop.is_set():return
                yield bytes(buf[:pcm.BLOCK]);del buf[:pcm.BLOCK]

def apply_gain(block,gain):
    gain=max(0.0,min(1.0,float(gain)))
    if gain==1:return block
    if gain==0:return SILENCE
    return struct.pack("<512h",*(int(x*gain) for x in struct.unpack("<512h",block)))

def paced_blocks(device,stop,notify=None,gain=None,producer=None,rate_ppm=None):
    """Bounded producer queue; independently timed silence or real PCM."""
    from contextlib import closing
    q=collections.deque(maxlen=CLIENT_LIMIT)
    lock=threading.Lock();errors=[];dropped=0;finished=False
    def capture():
        nonlocal dropped,finished
        try:
            with closing((producer or capture_blocks)(device,stop)) as blocks:
                for b in blocks:
                    if stop.is_set():break
                    if len(b)!=pcm.BLOCK:raise ValueError("capture block length")
                    with lock:
                        if len(q)==CLIENT_LIMIT:dropped+=1
                        q.append(b)
        except Exception as exc:
            with lock:errors.append(exc)
        finally:
            with lock:finished=True
    worker=threading.Thread(target=capture,daemon=True);worker.start()
    deadline=time.monotonic();report_at=deadline+1
    primed=False;silence=0;sent=0;late=0;peak_l=peak_r=0
    first_real=False;launch=deadline
    try:
        while not stop.is_set():
            delay=deadline-time.monotonic()
            if delay>0:time.sleep(delay)  # Python 3.11+ Windows high-resolution timer
            if stop.is_set():break
            now=time.monotonic()
            if now-deadline>8*PERIOD:
                late+=1;deadline=now
            with lock:
                if errors:raise errors[0]
                if finished and not stop.is_set():raise EOFError("capture worker ended")
                if not primed and len(q)>=CLIENT_PREFILL:primed=True
                if primed and q:b=q.popleft();real=True
                else:b=SILENCE;real=False;primed=False
                depth=len(q);drop=dropped
            if not real:silence+=1
            elif not first_real:
                first_real=True
                if notify:notify(f'First captured PCM in {(now-launch)*1000:.0f}ms')
            b=apply_gain(b,gain() if gain else 1.0)
            if notify:
                samples=struct.unpack("<512h",b)
                peak_l=max(peak_l,max(map(abs,samples[::2])))
                peak_r=max(peak_r,max(map(abs,samples[1::2])))
            sent+=1
            if notify and now>=report_at:
                notify(f"Capture TX: {'audio' if real else 'silence'} | Q={depth}/{CLIENT_LIMIT} DROP={drop} SIL={silence}/{sent} LATE={late} | peak L={100*peak_l/32768:.0f}% R={100*peak_r/32768:.0f}%")
                report_at=now+1;peak_l=peak_r=0
            yield b
            # Rate command is bounded; positive ppm fills the gateway faster.
            ppm=max(-300.0,min(300.0,float(rate_ppm()))) if rate_ppm else 0.0
            deadline+=PERIOD/(1.0+ppm*1e-6)
    finally:
        stop.set();worker.join(2)

def upload(host,sink,device,stop,port=CAPTURE_PORT,notify=None,gain=None,rate_ppm=None):
    from contextlib import closing
    started=time.monotonic()
    with socket.create_connection((host,port),5) as sock:
        connected=time.monotonic()
        sock.settimeout(5);sock.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
        sock.sendall(pcm.packet(SOURCE_OPEN,1,socket.inet_aton(sink)+FORMAT,flags=0))
        h=pcm.recv_exact(sock,pcm.HEADER.size)
        data=pcm.recv_exact(sock,4)
        sid=struct.unpack("!I",data)[0]
        if not sid or h!=pcm.packet(SOURCE_OPEN,1,data)[:pcm.HEADER.size]:raise ValueError("invalid source ACK")
        if notify:notify(f"Capture connected: {device} -> {sink}; TCP={(connected-started)*1000:.0f}ms ACK={(time.monotonic()-connected)*1000:.0f}ms; priming PCM")
        seq=2
        with closing(paced_blocks(device,stop,notify,gain,rate_ppm=rate_ppm)) as blocks:
            for block in blocks:
                sock.sendall(pcm.packet(SOURCE_PCM,seq,block,flags=0))
                if seq==2 and notify:notify(f'Capture first PCM sent in {(time.monotonic()-started)*1000:.0f}ms; waiting for sink')
                seq=(seq+1)&0xffffffff
                if stop.is_set():break

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--list",action="store_true")
    p.add_argument("--host",default="192.168.7.74")
    p.add_argument("--sink");p.add_argument("--device");p.add_argument("--port",type=int,default=CAPTURE_PORT)
    a=p.parse_args()
    if a.list:
        for d in devices():print(*d,sep=" | ")
        return
    if not a.sink or not a.device:p.error("specify --sink and --device")
    stop=threading.Event()
    try:upload(a.host,a.sink,a.device,stop,a.port,print)
    except KeyboardInterrupt:stop.set()
if __name__=="__main__":main()
