#!/usr/bin/env python3
"""A6 experimental independent audio publisher/subscriber service.
TCP 48725. IP allowlists, trusted LAN only. No implicit route or public access.
Publish OPEN 0x14, FORMAT -> ACK FORMAT; source PCM 0x13 request flags=0.
Subscribe OPEN 0x15, source IPv4 -> ACK FORMAT; PCM 0x11 response frames.
List 0x16 empty -> ACK concatenated authorized active IPv4 addresses.
One publisher per IP; each listener has independent bounded PCM queue.
"""
import argparse
import collections
import socket
import struct
import threading
import time
from contextlib import closing
import a2xbus_radio as pcm
from a2xbus_capture import FORMAT,recv_frame,SOURCE_PCM

PORT=48725
PUBLISH,SUBSCRIBE,LIST=0x14,0x15,0x16
MAX_BLOCKS=48
MAX_LISTENERS=4

class Listener:
    def __init__(self):
        self.cv=threading.Condition();self.q=collections.deque(maxlen=MAX_BLOCKS)
        self.closed=False;self.drops=0
    def put(self,b):
        with self.cv:
            if self.closed:return
            if len(self.q)==MAX_BLOCKS:self.drops+=1
            self.q.append(b);self.cv.notify()
    def take(self,prefill=1):
        with self.cv:
            deadline=time.monotonic()+5
            while len(self.q)<prefill and not self.closed:
                remaining=deadline-time.monotonic()
                if remaining<=0:raise TimeoutError("publisher stalled")
                self.cv.wait(remaining)
            if self.closed:raise EOFError("publisher closed")
            return self.q.popleft()
    def close(self):
        with self.cv:self.closed=True;self.q.clear();self.cv.notify_all()

class Registry:
    def __init__(self,publish,subscribe):
        self.publish=set(publish);self.subscribe=set(subscribe)
        self.lock=threading.Lock();self.sources={}
    def start(self,peer):
        with self.lock:
            if peer not in self.publish or peer in self.sources:raise ValueError("publisher not authorized or already active")
            self.sources[peer]=set()
    def put(self,peer,b):
        with self.lock:
            for listener in self.sources[peer]:listener.put(b)
    def end(self,peer):
        with self.lock:
            for listener in self.sources.pop(peer,set()):listener.close()
    def list(self,peer):
        with self.lock:return sorted(ip for ip in self.sources if (peer,ip) in self.subscribe)
    def attach(self,peer,source):
        with self.lock:
            if (peer,source) not in self.subscribe or source not in self.sources:raise ValueError("source unavailable or not authorized")
            listeners=self.sources[source]
            if len(listeners)>=MAX_LISTENERS:raise ValueError("listener limit")
            listener=Listener();listeners.add(listener);return listener
    def detach(self,source,listener):
        with self.lock:
            self.sources.get(source,set()).discard(listener);listener.close()

def initial(conn):
    h=pcm.recv_exact(conn,pcm.HEADER.size)
    magic,ver,op,flags,seq,n,crc=pcm.HEADER.unpack(h)
    sizes={PUBLISH:8,SUBSCRIBE:4,LIST:0}
    if (magic,ver,flags,seq)!=(b"AXB1",1,0,1) or op not in sizes or n!=sizes[op]:
        raise ValueError("invalid A6 OPEN")
    b=pcm.recv_exact(conn,n)
    if h!=pcm.packet(op,1,b,flags=0)[:pcm.HEADER.size]:raise ValueError("bad A6 OPEN CRC")
    return op,b

def handle(conn,peer,registry):
    pub=False;listener=None;source=None;blocks=0
    try:
        with conn:
            conn.settimeout(5);conn.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
            op,data=initial(conn)
            if op==LIST:
                conn.sendall(pcm.packet(LIST,1,b"".join(socket.inet_aton(x) for x in registry.list(peer))))
            elif op==PUBLISH:
                if data!=FORMAT:raise ValueError("unsupported format")
                registry.start(peer);pub=True
                conn.sendall(pcm.packet(PUBLISH,1,FORMAT))
                print(f"AXPUB OPEN {peer}",flush=True)
                seq=2
                while True:
                    b=recv_frame(conn,SOURCE_PCM,seq,pcm.BLOCK)
                    registry.put(peer,b);blocks+=1;seq=(seq+1)&0xffffffff
                    if blocks%5168==0:print(f"AXPUB {peer} RX={blocks}",flush=True)
            else:
                source=socket.inet_ntoa(data);listener=registry.attach(peer,source)
                b=listener.take(prefill=12)
                conn.sendall(pcm.packet(SUBSCRIBE,1,FORMAT))
                print(f"AXSUB OPEN {peer} <- {source}",flush=True)
                seq=2
                while True:
                    conn.sendall(pcm.packet(pcm.PCM,seq,b));blocks+=1;seq=(seq+1)&0xffffffff
                    if blocks%5168==0:print(f"AXSUB {peer} TX={blocks} DROP={listener.drops}",flush=True)
                    b=listener.take()
    except (OSError,EOFError,ValueError) as exc:
        print(f"AXA6 END {peer}: {exc}",flush=True)
    finally:
        if pub:
            registry.end(peer);print(f"AXPUB CLOSE {peer} RX={blocks}",flush=True)
        if listener:
            registry.detach(source,listener);print(f"AXSUB CLOSE {peer} TX={blocks} DROP={listener.drops}",flush=True)

def serve(bind,port,publish,subscribe):
    reg=Registry(publish,subscribe);allowed=reg.publish|{p for p,_ in reg.subscribe}
    slots=threading.BoundedSemaphore(16)
    def worker(c,p):
        try:handle(c,p,reg)
        finally:slots.release()
    with socket.socket() as sock:
        sock.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
        sock.bind((bind,port));sock.listen(16)
        print(f"AXA6 LISTEN {bind}:{port} PUBLISH={len(publish)}",flush=True)
        while True:
            c,(p,_)=sock.accept()
            if p not in allowed or not slots.acquire(False):c.close();continue
            try:threading.Thread(target=worker,args=(c,p),daemon=True).start()
            except RuntimeError:c.close();slots.release()

def request(sock,op,data=b""):
    sock.sendall(pcm.packet(op,1,data,flags=0))
    h=pcm.recv_exact(sock,pcm.HEADER.size)
    n=pcm.HEADER.unpack(h)[5]
    if n>1024:raise ValueError("invalid A6 reply size")
    b=pcm.recv_exact(sock,n)
    if h!=pcm.packet(op,1,b)[:pcm.HEADER.size]:raise ValueError("invalid A6 reply")
    return b

def list_sources(host,port=PORT):
    with socket.create_connection((host,port),5) as sock:
        b=request(sock,LIST)
        if len(b)%4:raise ValueError("invalid source list")
        return [socket.inet_ntoa(b[i:i+4]) for i in range(0,len(b),4)]

def subscribe_blocks(host,source,stop,port=PORT):
    with socket.create_connection((host,port),5) as sock:
        sock.settimeout(5)
        if request(sock,SUBSCRIBE,socket.inet_aton(source))!=FORMAT:raise ValueError("bad subscription format")
        seq=2
        while not stop.is_set():
            h=pcm.recv_exact(sock,pcm.HEADER.size)
            b=pcm.recv_exact(sock,pcm.BLOCK)
            if h!=pcm.packet(pcm.PCM,seq,b)[:pcm.HEADER.size]:raise ValueError("invalid subscriber PCM")
            yield b;seq=(seq+1)&0xffffffff

def resilient_subscribe_blocks(host,source,stop,port=PORT,*,retry_min=1.0,retry_max=5.0):
    """Reconnect only on transport failures. Invalid frames stay fail-closed."""
    delay=retry_min
    while not stop.is_set():
        try:
            with closing(subscribe_blocks(host,source,stop,port)) as blocks:
                for b in blocks:
                    delay=retry_min
                    yield b
                return
        except (OSError,EOFError) as exc:
            print(f"AXSUB reconnect in {delay:g}s: {exc}",flush=True)
            if stop.wait(delay):return
            delay=min(retry_max,delay*2)


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("mode",choices=["serve","list","listen"])
    p.add_argument("--host",default="192.168.7.74");p.add_argument("--bind",default="127.0.0.1")
    p.add_argument("--port",type=int,default=PORT)
    p.add_argument("--publish",action="append",default=[])
    p.add_argument("--subscribe",action="append",default=[],help="listener-ip:publisher-ip")
    p.add_argument("--source")
    p.add_argument("--device",type=int,help="sounddevice output index")
    p.add_argument("--once",action="store_true",help="listen once, without reconnecting")
    a=p.parse_args()
    try:
        if a.mode=="serve":
            routes=[tuple(x.split(":")) for x in a.subscribe]
            for ip in a.publish:socket.inet_aton(ip)
            for peer,source in routes:socket.inet_aton(peer);socket.inet_aton(source)
            serve(a.bind,a.port,a.publish,routes)
        elif a.mode=="list":
            for ip in list_sources(a.host,a.port):print(ip)
        else:
            if not a.source:p.error("--source required")
            import sounddevice as sd
            stop=threading.Event()
            subscribe=subscribe_blocks if a.once else resilient_subscribe_blocks
            with closing(subscribe(a.host,a.source,stop,a.port)) as blocks:
                with sd.RawOutputStream(samplerate=44100,channels=2,dtype="int16",latency="high",device=a.device) as out:
                    for b in blocks:out.write(b)
    except KeyboardInterrupt:pass
if __name__=="__main__":main()
