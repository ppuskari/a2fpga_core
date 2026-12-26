#!/usr/bin/env python3
"""AudioFX P2/P3: AXB1 discovery/control, atomic live DSP chains."""
import argparse
import json
import math
import socket
import socketserver
import struct
import threading
import time
from contextlib import closing
from pathlib import Path
from itertools import chain
import a2xbus_publish as pub
import a2xbus_radio as pcm
from a2xbus_capture import FORMAT, SOURCE_PCM

PORT = 48726
DESCRIBE, STATUS, CONFIGURE = 0x70, 0x71, 0x72

def validate(c):
    if not isinstance(c, dict) or set(c) != {'bypass','stages'} or type(c['bypass']) is not bool:
        raise ValueError('expected bypass and stages')
    if not isinstance(c['stages'], list) or len(c['stages']) > 8:
        raise ValueError('maximum eight stages')
    for s in c['stages']:
        if not isinstance(s,dict) or set(s) != {'kind','db','enabled'} or type(s['enabled']) is not bool:
            raise ValueError('invalid stage')
        lo,hi = {'gain':(-96,24),'clip':(-96,0)}.get(s['kind'],(1,0))
        if type(s['db']) not in (int,float) or not math.isfinite(s['db']) or not lo <= s['db'] <= hi:
            raise ValueError('invalid stage kind or dB')
    return c

def peaks(samples):
    return [max(map(abs,samples[i::2]),default=0) for i in (0,1)]

def process(block,c):
    if not block or len(block)%4: raise ValueError('invalid PCM')
    samples=struct.unpack('<'+'h'*(len(block)//2),block)
    pin=peaks(samples)
    stages=[s for s in c['stages'] if s['enabled']]
    if c['bypass'] or not stages:
        return block,pin,pin
    out=list(samples)
    for s in stages:
        factor=10**(s['db']/20)
        if s['kind']=='gain': out=[v*factor for v in out]
        else:
            limit=32767*factor
            out=[max(-limit,min(limit,v)) for v in out]
    out=[max(-32768,min(32767,round(v))) for v in out]
    return struct.pack('<'+'h'*len(out),*out),pin,peaks(out)

class State:
    def __init__(self,c,path=None):
        self.lock=threading.Lock()
        self.config=validate(c)
        self.path=path
        self.started=time.monotonic()
        self.stats=dict(blocks=0,bytes=0,input=[0,0],output=[0,0],processing_us=0,active=False,error='')
    def configure(self,c):
        c=validate(c)
        with self.lock:
            if self.path:
                tmp=self.path.with_suffix('.tmp')
                tmp.write_text(json.dumps(c))
                tmp.replace(self.path)
            self.config=c
    def status(self):
        with self.lock:
            return dict(config=self.config,**self.stats,uptime_s=int(time.monotonic()-self.started))
    def update(self,**kw):
        with self.lock:self.stats.update(kw)

def decode(h,b):
    magic,ver,op,flags,seq,n,crc=pcm.HEADER.unpack(h)
    if n!=len(b) or n>1024 or h!=pcm.packet(op,seq,b,flags=flags)[:pcm.HEADER.size] or magic!=b'AXB1' or ver!=1:
        raise ValueError('invalid AXB1')
    return op,flags,seq

def encode(op,seq,obj):
    b=json.dumps(obj,separators=(',',':'),allow_nan=False).encode()
    if len(b)>1024: raise ValueError('oversize response')
    return pcm.packet(op,seq,b)

def serve_control(bind,port,allowed,state,descriptor):
    class TCP(socketserver.BaseRequestHandler):
        def handle(self):
            if self.client_address[0] not in allowed:return
            s=self.request;s.settimeout(2)
            try:
                h=pcm.recv_exact(s,pcm.HEADER.size)
                n=pcm.HEADER.unpack(h)[5]
                if n>1024:return
                b=pcm.recv_exact(s,n);op,flags,seq=decode(h,b)
                if flags or seq!=1:return
                try:
                    if op==DESCRIBE and not b:result=descriptor
                    elif op==STATUS and not b:result=state.status()
                    elif op==CONFIGURE:
                        state.configure(json.loads(b));result={'ok':True}
                    else:raise ValueError('unsupported request')
                except (ValueError,TypeError,KeyError,OSError) as e:result={'error':str(e)[:160]}
                s.sendall(encode(op,seq,result))
            except (OSError,EOFError,ValueError):pass
    class UDP(socketserver.BaseRequestHandler):
        def handle(self):
            if self.client_address[0] not in allowed:return
            data,s=self.request
            try:
                op,flags,seq=decode(data[:pcm.HEADER.size],data[pcm.HEADER.size:])
                if (op,flags,seq)==(DESCRIBE,0,0) and len(data)==pcm.HEADER.size:
                    s.sendto(encode(op,seq,descriptor),self.client_address)
            except (ValueError,struct.error,OSError):pass
    class T(socketserver.TCPServer):allow_reuse_address=True
    class U(socketserver.UDPServer):allow_reuse_address=True
    tcp=T((bind,port),TCP)
    try:udp=U((bind,port),UDP)
    except Exception:tcp.server_close();raise
    for server in (tcp,udp):threading.Thread(target=server.serve_forever,daemon=True).start()
    return tcp,udp

def relay(a,state,stop):
    with closing(pub.subscribe_blocks(a.host,a.source,stop,a.pcm_port)) as blocks:
        first=next(blocks,None)
        if first is None:return
        with socket.create_connection((a.host,a.pcm_port),5,source_address=(a.output_bind,0)) as out:
            if out.getsockname()[0]==a.source:raise ValueError('self route')
            out.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
            if pub.request(out,pub.PUBLISH,FORMAT)!=FORMAT:raise ValueError('publish format')
            state.update(active=True,error='')
            seq=2;count=0;deadline=time.monotonic()+1;pin=[0,0];pout=[0,0];elapsed=0
            for block in chain((first,),blocks):
                if stop.is_set():break
                with state.lock:c=state.config
                t=time.perf_counter_ns()
                data,i,o=process(block,c)
                elapsed+=(time.perf_counter_ns()-t)//1000
                out.sendall(pcm.packet(SOURCE_PCM,seq,data,flags=0))
                seq=(seq+1)&0xffffffff;count+=1
                pin=list(map(max,pin,i));pout=list(map(max,pout,o))
                if time.monotonic()>=deadline:
                    state.update(blocks=count,bytes=count*pcm.BLOCK,input=pin,output=pout,processing_us=elapsed)
                    pin=[0,0];pout=[0,0];elapsed=0;deadline=time.monotonic()+1

def rpc(host,port,op,obj=None):
    b=b'' if obj is None else json.dumps(obj,separators=(',',':')).encode()
    if len(b)>1024:raise ValueError('oversize request')
    with socket.create_connection((host,port),3) as s:
        s.sendall(pcm.packet(op,1,b,flags=0))
        h=pcm.recv_exact(s,pcm.HEADER.size);n=pcm.HEADER.unpack(h)[5]
        if n>1024:raise ValueError('oversize response')
        b=pcm.recv_exact(s,n)
        if decode(h,b)!=(op,1,1):raise ValueError('unexpected response')
        return json.loads(b)

def discover(host,port):
    found=[]
    with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1)
        s.sendto(pcm.packet(DESCRIBE,0,b'',flags=0),(host,port))
        end=time.monotonic()+1
        while time.monotonic()<end:
            s.settimeout(max(.001,end-time.monotonic()))
            try:d,peer=s.recvfrom(2048)
            except socket.timeout:break
            try:
                if decode(d[:pcm.HEADER.size],d[pcm.HEADER.size:])==(DESCRIBE,1,0):
                    found.append(dict(json.loads(d[pcm.HEADER.size:]),host=peer[0]))
            except (ValueError,struct.error):continue
    return found

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('mode',choices=['serve','discover','describe','status','configure'])
    p.add_argument('--host',default='127.0.0.1')
    p.add_argument('--port',type=int,default=PORT)
    p.add_argument('--pcm-port',type=int,default=48725)
    p.add_argument('--source')
    p.add_argument('--bind',default='127.0.0.1')
    p.add_argument('--output-bind',default='0.0.0.0')
    p.add_argument('--allow',action='append',default=[])
    p.add_argument('--config',type=Path)
    p.add_argument('--chain')
    a=p.parse_args()
    if a.mode!='serve':
        result=discover(a.host,a.port) if a.mode=='discover' else rpc(a.host,a.port,{'describe':DESCRIBE,'status':STATUS,'configure':CONFIGURE}[a.mode],json.loads(a.chain) if a.mode=='configure' else None)
        print(json.dumps(result,indent=2));return
    if not a.source:p.error('--source required')
    c=json.loads(a.config.read_text()) if a.config and a.config.exists() else {'bypass':False,'stages':[{'kind':'gain','db':0,'enabled':True}]}
    state=State(c,a.config);stop=threading.Event()
    desc=dict(kind='audio.processor',version=1,control_port=a.port,pcm_port=a.pcm_port,gateway=a.host,source=a.source,format=[44100,2,16],stages=['gain','clip'])
    servers=serve_control(a.bind,a.port,set(a.allow)|{'127.0.0.1',a.bind},state,desc)
    print('AudioFX control ready',flush=True)
    try:
        while not stop.is_set():
            try:relay(a,state,stop)
            except (OSError,EOFError,ValueError) as e:
                state.update(active=False,error=str(e)[:160]);print('AudioFX retry:',e,flush=True)
            state.update(active=False);stop.wait(1)
    except KeyboardInterrupt:pass
    finally:
        stop.set()
        for s in servers:s.shutdown();s.server_close()

if __name__=='__main__':main()
