#!/usr/bin/env python3
"""A2XBus Radio A1.1: gateway-owned catalog and per-endpoint selection.
Static catalog plus explicitly enabled live directories. No client-supplied URL RPC.
Control port 48723 is separate from unchanged AXB PCM port 48722.
Selection applies at the next PCM OPEN, never silently interrupts audio.
"""
import argparse
import ipaddress
import json
import secrets
import time
import socket
import socketserver
import struct
import threading
import unicodedata
import zlib
from types import SimpleNamespace
from pathlib import Path
from urllib.parse import urlsplit

import a2xbus_radio as pcm
import a2xbus_capture as capture
from live_directory import LiveDirectory, RadioBrowserProvider, InternetRadioProvider, resolve_stream

CAPS, SEARCH, SELECT, STATUS = 0x20, 0x21, 0x22, 0x23
DESCRIBE, SEARCH_SMALL = 0x24, 0x25
FAVORITES_SMALL, HISTORY_SMALL, FAVORITE_SET = 0x26, 0x27, 0x28
FAVORITES, HISTORY = 0x29, 0x2a
LOOKUP, ROUTE_SET, ROUTE_POLL = 0x2b, 0x31, 0x32
NOW_PLAYING=0x33
FEATURES = 0x27 # catalog/select/status + stateless lookup
ROUTE_FEATURE = 0x40
LIVE_FEATURE = 0x80
SMALL_PAGE = 3
RESOURCE = struct.Struct('!BBBBHH32s')  # version, type, features, small page, PCM/control ports, name
RESPONSE, ERROR = 1, 2
MAX_PAYLOAD, PAGE = 1024, 8
RECORD = struct.Struct("!I H 40s 20s")
SEARCH_HEADER = struct.Struct("!HHB")  # offset, total, count
NO_SELECTION = 0

def display(value, width):
    value = unicodedata.normalize("NFKD", str(value)).encode("ascii", "ignore")
    return bytes(c if 32 <= c <= 126 else 32 for c in value)[:width].ljust(width, b" ")

def read_frame(sock):
    h = pcm.recv_exact(sock, pcm.HEADER.size)
    magic, ver, op, flags, seq, n, crc = pcm.HEADER.unpack(h)
    if magic != b"AXB1" or ver != 1 or flags or n > MAX_PAYLOAD:
        raise ValueError("invalid control header")
    data = pcm.recv_exact(sock, n)
    if zlib.crc32(data) & 0xffffffff != crc:
        raise ValueError("invalid control CRC")
    return op, seq, data

def load_catalog(path):
    entries = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(entries, list) or not 1 <= len(entries) <= 65535:
        raise ValueError("catalog must contain 1..65535 stations")
    out = {}
    for e in entries:
        sid = e["id"]
        if type(sid) != int or not 1 <= sid <= 0xffffffff or sid in out:
            raise ValueError("station IDs must be unique nonzero uint32")
        url = e["url"]
        u = urlsplit(url)
        if u.scheme not in ("http", "https") or not u.hostname or u.username or u.password:
            raise ValueError("catalog requires HTTP(S) URL without credentials")
        name, genre = e["name"], e.get("genre", "")
        rate = e.get("bitrate", 0)
        if not isinstance(name, str) or not name.strip() or not isinstance(genre, str):
            raise ValueError("station name/genre invalid")
        if type(rate) != int or not 0 <= rate <= 65535:
            raise ValueError("bitrate out of range")
        out[sid] = dict(id=sid, name=name, genre=genre, url=url, bitrate=rate, search=str(e.get('search',''))[:512])
    return out

class State:
    def __init__(self, catalog, default, gain, name, pcm_port=48722, control_port=48723, routes=(), providers=None, metadata=False, timing=False):
        if default not in catalog:
            raise ValueError("default ID not present in catalog")
        self.catalog, self.default, self.gain = catalog, default, gain
        self.name = name
        self.pcm_port, self.control_port = pcm_port, control_port
        self.lock = threading.Lock()
        self.selected, self.active = {}, {}
        self.routes=set(routes) # explicit (controller IP, sink IP)
        self.pending={}
        self.sources={}  # transient capture sessions indexed by authorized sink
        self.metadata=metadata;self.titles={};self.timing=timing

        self.changed = threading.Condition(self.lock)
        self.live=LiveDirectory(providers or {},catalog)

    def station(self,sid):
        return self.catalog.get(sid) or self.live.get(sid)

    def update_title(self,peer,sid,title):
        with self.lock:
            if self.active.get(peer)==sid:self.titles[peer]=title
    def control(self, peer, op, data):
        if op==capture.CAPTURE_STATUS and len(data)==4:
            target=socket.inet_ntoa(data)
            if target!=peer and (peer,target) not in self.routes:raise ValueError('route not authorized')
            with self.lock:source=self.sources.get(target)
            return capture.CAPTURE_INFO.pack(*(source.snapshot() if source else (0,0,0,0,0,0,0,0)))
        if op==NOW_PLAYING and len(data) in (0,4):
            target=socket.inet_ntoa(data) if data else peer
            if target!=peer and (peer,target) not in self.routes:raise ValueError("route not authorized")
            with self.lock:
                sid=self.active.get(target,0)
                title=self.titles.get(target,"") if sid else ""
            return struct.pack("!IB",sid,int(self.metadata))+title.encode("utf-8")[:180].decode("utf-8","ignore").encode("utf-8")
        if op == CAPS and not data:
            # protocol major/minor, page size, capability bits, printable gateway name
            return bytes((1, 1, PAGE, 7)) + display(self.name, 32)
        if op == DESCRIBE and not data:
            return RESOURCE.pack(1, 1, FEATURES | (LIVE_FEATURE if self.live.providers else 0) | (ROUTE_FEATURE if any(c==peer for c,_ in self.routes) else 0), SMALL_PAGE, self.pcm_port, self.control_port, display(self.name, 32))
        if op in (SEARCH, SEARCH_SMALL) and 2 <= len(data) <= 66:
            offset = int.from_bytes(data[:2], "big")
            query = data[2:].decode("ascii").strip().casefold()
            size = PAGE if op == SEARCH else SMALL_PAGE
            # Compact alias for existing A3 MCU transport (no new opcode).
            # The Apple II asks for @N: with offset zero to display its own title.
            if query=="@n:" and offset==0:
                with self.lock:
                    sid=self.active.get(peer,0)
                    title=self.titles.get(peer,"") if sid else ""
                if not title:return SEARCH_HEADER.pack(0,0,0)
                title=display(title,60)
                return SEARCH_HEADER.pack(0,1,1)+RECORD.pack(sid,0,title[:40],title[40:])
            if len(query)>=3 and query[0]=="@" and query[2]==":":
                total,page=self.live.page(query[1].upper(),query[3:],offset,size)
            else:
                matches=[s for s in self.catalog.values() if query in (s['name']+' '+s['genre']+' '+s.get('search','')).casefold()]
                total,page=len(matches),matches[offset:offset+size]
            return SEARCH_HEADER.pack(offset,total,len(page))+b"".join(
                RECORD.pack(s["id"],s["bitrate"],display(s["name"],40),display(s["genre"],20)) for s in page)
        if op == LOOKUP and len(data) in (4,8,12,16,20,24,28,32):
            ids=struct.unpack("!"+"I"*(len(data)//4),data)
            # Preserve order and cardinality even if the catalog removed a saved ID.
            records=[self.station(i) or dict(id=i,bitrate=0,name="[Station unavailable]",genre="") for i in ids]
            return SEARCH_HEADER.pack(0,len(ids),len(ids))+b"".join(
                RECORD.pack(s["id"],s["bitrate"],display(s["name"],40),display(s["genre"],20)) for s in records)
        if op == ROUTE_SET and len(data)==9:
            sink=socket.inet_ntoa(data[:4])
            action,sid=struct.unpack("!BI",data[4:])
            if (peer,sink) not in self.routes:raise ValueError("route not authorized")
            if action not in (1,2) or (action==1 and self.station(sid) is None) or (action==2 and sid):raise ValueError("invalid route")
            with self.lock:
                ident=secrets.randbits(32) or 1
                self.pending[sink]=(ident,action,sid,time.monotonic()+15)
            return struct.pack("!I",ident)
        if op == ROUTE_POLL and len(data)==4:
            if not any(s==peer for _,s in self.routes):raise ValueError("sink not authorized")
            ack=struct.unpack("!I",data)[0]
            with self.lock:
                entry=self.pending.get(peer)
                if entry and (entry[0]==ack or entry[3]<time.monotonic()):
                    self.pending.pop(peer,None);entry=None
                if not entry:return bytes(9)
                ident,action,sid,_=entry
                if action==1:self.selected[peer]=sid
                return struct.pack("!IBI",ident,action,sid)
        if op == SELECT and len(data) == 4:
            sid = int.from_bytes(data, "big")
            if self.station(sid) is None:
                raise ValueError("unknown station")
            with self.lock:
                self.selected[peer] = sid
            return struct.pack("!I", sid)
        if op == STATUS and not data:
            with self.lock:
                return struct.pack("!II", self.selected.get(peer, self.default),
                                   self.active.get(peer, NO_SELECTION))
        raise ValueError("unsupported operation or invalid length")

class ControlHandler(socketserver.BaseRequestHandler):
    def handle(self):
        peer = self.client_address[0]
        if peer not in self.server.allowed:
            return
        self.request.settimeout(3)
        try:
            op, seq, data = read_frame(self.request)
            try:
                response = self.server.state.control(peer, op, data)
                flags = RESPONSE
            except (ValueError, UnicodeError, OSError) as exc:
                response = str(exc).encode("ascii", "replace")[:80]
                flags = RESPONSE | ERROR
            self.request.sendall(pcm.packet(op, seq, response, flags))
        except (OSError, ValueError, EOFError):
            return

class DiscoveryHandler(socketserver.BaseRequestHandler):
    def handle(self):
        data, sock = self.request
        peer=self.client_address[0]
        if peer not in self.server.allowed or len(data) not in (pcm.HEADER.size,pcm.HEADER.size+4):
            return
        magic,ver,op,flags,seq,n,crc=pcm.HEADER.unpack_from(data)
        body=data[pcm.HEADER.size:]
        if magic!=b'AXB1' or ver!=1 or flags or n!=len(body) or zlib.crc32(body)&0xffffffff!=crc:
            return
        if op==DESCRIBE and n==0:
            pass
        elif op==ROUTE_POLL and n==4 and seq and any(s==peer for _,s in self.server.state.routes):
            pass
        else:
            return
        # Only discovery and authorized sink polling over UDP. Never permit
        # route submission, arbitrary control or error amplification here.
        try:
            response=self.server.state.control(peer,op,body)
            sock.sendto(pcm.packet(op,seq,response,RESPONSE),self.client_address)
        except (ValueError,OSError):
            return

class DiscoveryServer(socketserver.UDPServer):
    allow_reuse_address = True

class ControlServer(socketserver.TCPServer):
    allow_reuse_address = True
    request_queue_size = 4

def serve_pcm(listener, state, allowed, max_streams=2):
    # Bounded outstanding handshakes; one active PCM session per peer.
    slots=threading.BoundedSemaphore(max_streams+2)
    def run(conn,peer):
        reserved=False
        try:
            with conn:
                with state.changed:
                    until=time.monotonic()+4
                    while peer in state.active or len(state.active)>=max_streams:
                        remaining=until-time.monotonic()
                        if remaining<=0: return
                        state.changed.wait(remaining)
                    sid=state.selected.get(peer,state.default)
                    source=state.sources.get(peer)
                    if source and source.sid!=sid:source=None
                    state.active[peer]=sid
                    state.titles.pop(peer,None)
                    reserved=True
                if source:
                    capture.serve_sink(conn,peer,source,timing=state.timing)
                    return
                station=state.station(sid)
                if station is None:raise ValueError('station unavailable')
                args=SimpleNamespace(tone=False,url=station['url'],gain=state.gain,live=station.get('live',False),timing=state.timing)
                if args.live:args.resolve=lambda:resolve_stream(station)
                if state.metadata:args.metadata=lambda title:state.update_title(peer,sid,title)
                print(f"AXR SELECT {peer} ID={sid} {station['name']} SOURCE_KBPS={station.get('bitrate',0)}",flush=True)
                pcm.serve_client(conn,peer,args)
        except (OSError,EOFError,ValueError) as exc:
            print(f'AXR END {peer}: {exc}',flush=True)
        finally:
            if reserved:
                with state.changed:
                    state.active.pop(peer,None)
                    state.titles.pop(peer,None)
                    state.changed.notify_all()
            slots.release()
    while True:
        conn,(peer,_)=listener.accept()
        if peer not in allowed or not slots.acquire(blocking=False):
            conn.close();continue
        try: threading.Thread(target=run,args=(conn,peer),daemon=True).start()
        except RuntimeError:
            conn.close();slots.release()

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--allow", action="append", required=True)
    p.add_argument("--catalog", required=True)
    p.add_argument("--default", type=int, required=True)
    p.add_argument("--route", action="append", default=[], metavar="CONTROLLER_IP:SINK_IP", help="explicitly permit a controller to queue play/stop for a sink")
    p.add_argument("--live-directory",action="append",choices=("radio-browser","internet-radio"),default=[])
    p.add_argument("--isolated-egress",action="store_true",help="confirm decoder/directory traffic cannot reach private/internal networks")
    p.add_argument("--state", help=argparse.SUPPRESS) # deprecated, intentionally ignored
    p.add_argument("--capture",action="store_true",help="enable authorized live PCM upload listener")
    p.add_argument("--capture-port",type=int,default=capture.CAPTURE_PORT)
    p.add_argument("--timing",action="store_true",help="A5R1 PCM delivery timing diagnostics")
    p.add_argument("--metadata",action="store_true",help="capture ICY StreamTitle from decoder verbose output")
    p.add_argument("--max-streams", type=int, default=2, choices=range(1,9))
    p.add_argument("--gain", type=float, default=0.8)
    p.add_argument("--name", default="A2XBUS-01")
    p.add_argument("--port", type=int, default=48722)
    p.add_argument("--control-port", type=int, default=48723)
    p.add_argument("--discovery-bind", help="UDP bind (0.0.0.0 enables LAN broadcast); defaults to --bind")
    a = p.parse_args()
    if a.capture and (not 1<=a.capture_port<=65535 or a.capture_port in (a.port,a.control_port)):p.error('capture port must be distinct')
    if not 0 <= a.gain <= 1 or a.port == a.control_port:
        p.error("gain must be 0..1 and ports must differ")
    allowed = {str(ipaddress.IPv4Address(ip)) for ip in a.allow}
    routes=[]
    for pair in a.route:
        try: controller,sink=(str(ipaddress.IPv4Address(x)) for x in pair.split(':'))
        except ValueError:p.error('route must be CONTROLLER_IP:SINK_IP')
        if controller not in allowed or sink not in allowed:p.error('both route endpoints must be allowlisted')
        routes.append((controller,sink))
    if a.state:print('AXR --state ignored: A3 profiles are client-owned',flush=True)
    if a.live_directory and not a.isolated_egress:p.error('live directories require --isolated-egress and actual network-level egress isolation')
    providers={}
    if 'radio-browser' in a.live_directory:providers['B']=RadioBrowserProvider()
    if 'internet-radio' in a.live_directory:providers['I']=InternetRadioProvider()
    state = State(load_catalog(a.catalog), a.default, a.gain, a.name, a.port, a.control_port, routes, providers, a.metadata, a.timing)
    with ControlServer((a.bind, a.control_port), ControlHandler) as control, DiscoveryServer((a.discovery_bind or a.bind, a.control_port), DiscoveryHandler) as discovery:
        control.allowed, control.state = allowed, state
        discovery.allowed, discovery.state = allowed, state
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind((a.bind, a.port))
            listener.listen(a.max_streams+2)
            worker = threading.Thread(target=control.serve_forever, daemon=True)
            worker.start()
            dw = threading.Thread(target=discovery.serve_forever, daemon=True)
            dw.start()
            print(f"AXR A5R4 PCM={a.port} CONTROL={a.control_port} UDP_ROUTE={a.control_port} STATIONS={len(state.catalog)}", flush=True)
            capture_listener=None
            try:
                if a.capture:
                    capture_listener=socket.socket(socket.AF_INET,socket.SOCK_STREAM)
                    capture_listener.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
                    capture_listener.bind((a.bind,a.capture_port));capture_listener.listen(4)
                    threading.Thread(target=capture.serve_ingest,args=(capture_listener,state,allowed),daemon=True).start()
                    print(f'AXCAP LISTEN={a.capture_port}',flush=True)
                serve_pcm(listener, state, allowed, a.max_streams)
            finally:
                if capture_listener:capture_listener.close()
                control.shutdown()
                discovery.shutdown()
                worker.join()
                dw.join()

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
