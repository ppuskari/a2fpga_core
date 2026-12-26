"""Native AudioFX worker transport adapter. No local audio device required."""
import argparse
import os
import socket
import subprocess
import threading
import sys
import ctypes
from ctypes import wintypes
from pathlib import Path
from contextlib import closing
import queue
import time
import struct
import signal
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import a2xbus_publish as pub
from a2xbus_resource import ResourceClient
import a2xbus_radio as pcm
from a2xbus_capture import FORMAT,SOURCE_PCM

def thread_count(pid):
    # Toolhelp snapshot, independent of the native worker and its GUI.
    class Entry(ctypes.Structure):
        _fields_ = [('size',wintypes.DWORD),('usage',wintypes.DWORD),
                    ('tid',wintypes.DWORD),('owner',wintypes.DWORD),
                    ('base',wintypes.LONG),('delta',wintypes.LONG),('flags',wintypes.DWORD)]
    k=ctypes.WinDLL('kernel32',use_last_error=True)
    k.CreateToolhelp32Snapshot.argtypes=[wintypes.DWORD,wintypes.DWORD]
    k.CreateToolhelp32Snapshot.restype=wintypes.HANDLE
    for fn in (k.Thread32First,k.Thread32Next):
        fn.argtypes=[wintypes.HANDLE,ctypes.POINTER(Entry)]
        fn.restype=wintypes.BOOL
    k.CloseHandle.argtypes=[wintypes.HANDLE]
    h=k.CreateToolhelp32Snapshot(4,0)
    if h==ctypes.c_void_p(-1).value:raise ctypes.WinError(ctypes.get_last_error())
    try:
        e=Entry();e.size=ctypes.sizeof(e);count=0
        ok=k.Thread32First(h,ctypes.byref(e))
        while ok:
            if e.owner==pid:count+=1
            e.size=ctypes.sizeof(e)
            ok=k.Thread32Next(h,ctypes.byref(e))
        return count
    finally:k.CloseHandle(h)

def watchdog(worker,stop,limit):
    while not stop.wait(.5):
        if worker.poll() is not None:return
        try:n=thread_count(worker.pid)
        except OSError as e:
            print('AudioFX watchdog snapshot failed:',e,file=sys.stderr);continue
        if n>=limit:
            print(f'AudioFX watchdog: PID {worker.pid}, {n} threads; terminating',file=sys.stderr,flush=True)
            worker.kill()
            return

BLOCK=1024
PERIOD=256/44100
SILENCE=bytes(BLOCK)

def offer(q,b):
    try:q.put_nowait(b)
    except queue.Full:
        try:q.get_nowait()
        except queue.Empty:pass
        q.put_nowait(b)

def clear(q):
    while True:
        try:q.get_nowait()
        except queue.Empty:return

def input_blocks(a,stop):
    if a.m11_host is not None:
        # M11 paces its own stream. Use the original, unflagged PCM OPEN.
        return ResourceClient(a.m11_host).pcm_blocks(a.m11_port,stop)
    return pub.subscribe_blocks(a.host,a.source,stop,a.port)

def input_loop(a,stop,q,connected,stats):
    attempts=0
    while not stop.is_set():
        try:
            with closing(input_blocks(a,stop)) as blocks:
                first=True
                for b in blocks:
                    if first:
                        print(f'AudioFX input connected at {time.perf_counter()-a.started:.3f}s; reconnects={attempts}',flush=True)
                        first=False
                        connected.set()
                    if q.full():stats['input_drops']+=1
                    offer(q,b)
        except (OSError,EOFError,ValueError) as e:
            print(f'AudioFX input unavailable: {e}',flush=True)
        connected.clear()
        clear(q)
        attempts+=1
        stats['input_retries']=attempts
        stop.wait(1)

def output_loop(a,stop,q,stats):
    attempts=0
    while not stop.is_set():
        try:
            with socket.create_connection((a.host,a.port),5,source_address=(a.bind,0)) as out:
                if out.getsockname()[0]==a.source:raise ValueError('self route')
                out.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
                if pub.request(out,pub.PUBLISH,FORMAT)!=FORMAT:raise ValueError('format mismatch')
                clear(q)
                print(f'AudioFX output connected at {time.perf_counter()-a.started:.3f}s; reconnects={attempts}',flush=True)
                seq=2
                while not stop.is_set():
                    try:b=q.get(timeout=.25)
                    except queue.Empty:continue
                    out.sendall(pcm.packet(SOURCE_PCM,seq,b,flags=0))
                    seq=(seq+1)&0xffffffff
        except (OSError,EOFError,ValueError) as e:
            print(f'AudioFX output unavailable: {e}',flush=True)
        attempts+=1
        stats['output_retries']=attempts
        stop.wait(1)

def transition(block,last,fade_in):
    samples=struct.unpack('<512h',block)
    if fade_in:
        return struct.pack('<512h',*(round(v*min(1,(i//2+1)/256)) for i,v in enumerate(samples)))
    return struct.pack('<512h',*(round(last[i%2]*(1-(i//2+1)/256)) for i in range(512)))

def exchange(worker,block):
    view=memoryview(block)
    while view:
        n=worker.stdin.write(view)
        if not n:raise EOFError('native worker input closed')
        view=view[n:]
    data=bytearray()
    while len(data)<BLOCK:
        part=worker.stdout.read(BLOCK-len(data))
        if not part:raise EOFError('native worker stopped')
        data.extend(part)
    return bytes(data)

def monitor_worker(worker,stop):
    # stderr is a separate control channel; stdout remains binary PCM.
    for line in iter(worker.stderr.readline,b''):
        msg=line.decode('utf-8',errors='replace').rstrip()
        if msg=='[LIFECYCLE] CLOSE_REQUEST':
            stop.set()
        print(msg,file=sys.stderr,flush=True)

def shutdown_guard(worker,stop):
    stop.wait()
    try:worker.wait(timeout=6)
    except subprocess.TimeoutExpired:
        print('AudioFX shutdown timeout; forcing worker exit',file=sys.stderr,flush=True)
        worker.kill()

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--host',required=True)
    source=p.add_mutually_exclusive_group(required=True)
    source.add_argument('--source',help='IPv4 publisher on the A2XBus gateway')
    source.add_argument('--m11-host',help='Direct M11 replay server, bypassing gateway input')
    p.add_argument('--m11-port',type=int,default=pcm.REPLAY_PORT)
    p.add_argument('--bind',default='0.0.0.0')
    p.add_argument('--port',type=int,default=48725)
    p.add_argument('--engine',required=True)
    p.add_argument('--plugin',nargs=2,action='append',default=[])
    p.add_argument('--max-threads',type=int,default=256,help='Windows worker thread limit; 0 disables')
    p.add_argument('--skip-midi-mapping',action='store_true',help='Experimental VST3 MIDI mapping bypass for all hosted plugins')
    a=p.parse_args()
    if not 1 <= a.m11_port <= 65535:p.error('invalid M11 port')
    if a.m11_host is not None and not a.m11_host.strip():p.error('empty M11 host')
    env=os.environ.copy()
    if a.skip_midi_mapping:env['AUDIOFX_SKIP_MIDI_MAPPING']='1'
    else:env.pop('AUDIOFX_SKIP_MIDI_MAPPING',None)
    if a.max_threads<0:p.error('max-threads must be nonnegative')
    if a.bind==a.source:p.error('output bind must differ from source')
    stop=threading.Event()
    cmd=[a.engine,'process']+[v for pair in a.plugin for v in pair]
    started=time.perf_counter()
    a.started=started
    print('AudioFX launching native worker',flush=True)
    worker=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0,env=env)
    threading.Thread(target=monitor_worker,args=(worker,stop),daemon=True).start()
    threading.Thread(target=shutdown_guard,args=(worker,stop),daemon=True).start()
    signal.signal(signal.SIGINT,lambda *_:stop.set())
    if hasattr(signal,'SIGBREAK'):signal.signal(signal.SIGBREAK,lambda *_:stop.set())
    if sys.platform=="win32" and a.max_threads:
        threading.Thread(target=watchdog,args=(worker,stop,a.max_threads),daemon=True).start()
    print(f'AudioFX worker spawned after {time.perf_counter()-started:.3f}s',flush=True)
    iq=queue.Queue(maxsize=48)
    oq=queue.Queue(maxsize=24)
    connected=threading.Event()
    stats=dict(input_drops=0,output_drops=0,input_retries=0,output_retries=0,underruns=0)
    threading.Thread(target=input_loop,args=(a,stop,iq,connected,stats),daemon=True).start()
    threading.Thread(target=output_loop,args=(a,stop,oq,stats),daemon=True).start()
    live=False
    last=(0,0)
    deadline=time.perf_counter()
    interrupted=deadline
    last_pcm=deadline
    report=deadline+5
    try:
        while not stop.is_set() and worker.poll() is None:
            now=time.perf_counter()
            block=None
            if live or (connected.is_set() and iq.qsize()>=12):
                try:block=iq.get_nowait()
                except queue.Empty:pass
            if block is not None:
                last_pcm=now
                if not live:
                    print(f'AudioFX source resumed after {now-interrupted:.2f}s; startup elapsed={now-started:.2f}s',flush=True)
                    block=transition(block,last,True)
                live=True
                last=struct.unpack('<2h',block[-4:])
            elif live and (not connected.is_set() or now-last_pcm>=.250):
                print('AudioFX source paused; rack remains active',flush=True)
                interrupted=now
                live=False
                block=transition(SILENCE,last,False)
                last=(0,0)
            elif live:
                stats['underruns']+=1
                # Conceal short starvation without declaring a source outage.
                block=transition(SILENCE,last,False)
                last=(0,0)
            else:block=SILENCE
            data=exchange(worker,block)
            if oq.full():stats['output_drops']+=1
            offer(oq,data)
            now=time.perf_counter()
            if now>=report:
                print(f'AudioFX t={now-started:.1f}s live={live} input={iq.qsize()}/48 output={oq.qsize()}/24 {stats}',flush=True)
                report=now+5
            # Small occupancy correction compensates independent source/local clocks.
            # Never run an unbounded catch-up burst after a scheduler stall.
            correction=max(-.005,min(.005,(iq.qsize()-12)*.00025)) if live else 0
            deadline+=PERIOD*(1-correction)
            if deadline<now-PERIOD*2:deadline=now
            stop.wait(max(0,deadline-now))
    except KeyboardInterrupt:pass
    except (EOFError,OSError) as e:print(str(e),file=sys.stderr)
    finally:
        stop.set()
        print('AudioFX stopping; closing PCM input',flush=True)
        try:worker.stdin.close()
        except OSError:pass
        try:worker.wait(timeout=6)
        except subprocess.TimeoutExpired:worker.kill();worker.wait()
        worker.stdout.close()
        print(f'AudioFX worker exited: {worker.returncode}',flush=True)
if __name__=='__main__':main()
