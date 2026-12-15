#!/usr/bin/env python3
"""Portable A2XBus resource client for Python 3 on Linux, macOS, Windows.
Discovery and control are separate from PCM. Gateway selection is per source
IPv4; this client controls its own endpoint identity, not another machine.
"""
import argparse
import socket
import struct
import time
import zlib
from a2xbus_radio import HEADER, packet, recv_exact, OPEN, PCM, FORMAT
from a2xbus_radio_gateway import DESCRIBE, RESOURCE, SEARCH, SEARCH_HEADER, RECORD, SELECT, STATUS, FAVORITES, HISTORY, FAVORITE_SET

def unpack_frame(h, data, op, seq):
    magic, ver, actual, flags, ident, n, crc = HEADER.unpack(h)
    if (magic, ver, actual, flags, ident) != (b"AXB1", 1, op, 1, seq):
        raise ValueError("invalid response or gateway error")
    if n != len(data) or n > 1024 or zlib.crc32(data) & 0xffffffff != crc:
        raise ValueError("response length/CRC")
    return data

def descriptor(data):
    version, kind, features, page, pcm_port, control_port, name = RESOURCE.unpack(data)
    if version != 1 or kind != 1 or not pcm_port or not control_port:
        raise ValueError("unknown resource")
    return dict(version=version, kind="radio", features=features, compact_page=page,
                pcm_port=pcm_port, control_port=control_port, name=name.decode("ascii").strip())

def discover(address="255.255.255.255", port=48723, timeout=1.0):
    found = {}
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.bind(("", 0))
        s.sendto(packet(DESCRIBE, 0, b"", 0), (address, port))
        end = time.monotonic()+timeout
        while time.monotonic()<end:
            s.settimeout(max(0.001,end-time.monotonic()))
            try:
                data, peer = s.recvfrom(1024)
            except socket.timeout:
                break
            if len(data)!=HEADER.size+RESOURCE.size:
                continue
            try:
                item=descriptor(unpack_frame(data[:HEADER.size],data[HEADER.size:],DESCRIBE,0))
            except (ValueError, UnicodeError, struct.error):
                continue
            item["host"]=peer[0]
            found[(peer[0],item["control_port"])]=item
    return list(found.values())

class ResourceClient:
    def __init__(self, host, port=48723, timeout=3):
        self.host, self.port, self.timeout=host, port, timeout
    def rpc(self, op, payload=b""):
        with socket.create_connection((self.host,self.port),self.timeout) as s:
            s.settimeout(self.timeout)
            s.sendall(packet(op,1,payload,0))
            h=recv_exact(s,HEADER.size)
            n=HEADER.unpack(h)[5]
            if n>1024:
                raise ValueError("oversize response")
            return unpack_frame(h,recv_exact(s,n),op,1)
    def describe(self):
        return descriptor(self.rpc(DESCRIBE))
    def search(self, query="", offset=0, view="catalog"):
        q=query.encode("ascii")
        if len(q)>64 or not 0<=offset<=65535:
            raise ValueError("query/offset out of bounds")
        op={"catalog":SEARCH,"favorites":FAVORITES,"history":HISTORY}[view]
        data=self.rpc(op,struct.pack("!H",offset)+q)
        start,total,count=SEARCH_HEADER.unpack_from(data)
        if start!=offset or count>8 or len(data)!=5+count*RECORD.size:
            raise ValueError("invalid search page")
        stations=[]
        for i in range(count):
            sid,bitrate,name,genre=RECORD.unpack_from(data,5+i*RECORD.size)
            stations.append(dict(id=sid,bitrate=bitrate,name=name.decode("ascii").strip(),genre=genre.decode("ascii").strip()))
        return dict(offset=start,total=total,stations=stations)
    def select(self,sid):
        got=struct.unpack("!I",self.rpc(SELECT,struct.pack("!I",sid)))[0]
        if got!=sid:
            raise ValueError("station selection mismatch")
        return got
    def favorite(self,sid,enabled=True):
        payload=struct.pack("!IB",sid,int(bool(enabled)))
        if self.rpc(FAVORITE_SET,payload)!=payload:
            raise ValueError("favorite acknowledgement mismatch")
    def pcm_blocks(self,port=48722,stop=None):
        """Validated little-endian 44100 Hz stereo PCM for the local sink."""
        with socket.create_connection((self.host,port),self.timeout) as s:
            s.settimeout(12)
            s.sendall(packet(OPEN,1,b"",0))
            h=recv_exact(s,HEADER.size)
            n=HEADER.unpack(h)[5]
            if n!=8:raise ValueError("unexpected PCM format length")
            if FORMAT.unpack(unpack_frame(h,recv_exact(s,n),OPEN,1))!=(44100,2,16,1,0):
                raise ValueError("unsupported PCM format")
            s.settimeout(3)
            seq=2
            while stop is None or not stop.is_set():
                h=recv_exact(s,HEADER.size)
                if HEADER.unpack(h)[5]!=1024:raise ValueError("bad PCM length")
                yield unpack_frame(h,recv_exact(s,1024),PCM,seq)
                seq=(seq+1)&0xffffffff
    def status(self):
        selected,active=struct.unpack("!II",self.rpc(STATUS))
        return dict(selected=selected,active=active)

def main():
    import json
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--host",default="127.0.0.1")
    p.add_argument("--port",type=int,default=48723)
    sub=p.add_subparsers(dest="cmd",required=True)
    d=sub.add_parser("discover");d.add_argument("--address",default="255.255.255.255")
    sub.add_parser("describe")
    q=sub.add_parser("search");q.add_argument("query",nargs="?",default="");q.add_argument("--offset",type=int,default=0);q.add_argument("--view",choices=("catalog","favorites","history"),default="catalog")
    f=sub.add_parser("favorite");f.add_argument("id",type=int);f.add_argument("--remove",action="store_true")
    t=sub.add_parser("select");t.add_argument("id",type=int)
    sub.add_parser("status")
    a=p.parse_args()
    c=ResourceClient(a.host,a.port)
    if a.cmd=="discover": result=discover(a.address,a.port)
    elif a.cmd=="describe": result=c.describe()
    elif a.cmd=="search": result=c.search(a.query,a.offset,a.view)
    elif a.cmd=="select": result=c.select(a.id)
    elif a.cmd=="favorite": c.favorite(a.id,not a.remove);result={"id":a.id,"favorite":not a.remove}
    else: result=c.status()
    print(json.dumps(result,indent=2))
if __name__=="__main__":
    main()
