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
from a2xbus_radio import HEADER, packet, recv_exact, OPEN, PCM, FORMAT, OPEN_PACED
from a2xbus_radio_gateway import DESCRIBE, RESOURCE, SEARCH, SEARCH_HEADER, RECORD, SELECT, STATUS, LOOKUP, ROUTE_SET, NOW_PLAYING
from a2radio_profiles import Profiles
from a2xbus_capture import CAPTURE_STATUS, CAPTURE_INFO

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
    def __init__(self, host, port=48723, timeout=3, profiles=None):
        self.host, self.port, self.timeout=host, port, timeout
        self.profiles=profiles or Profiles()
        self.profile_key=f'{host}:{port}'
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
        live={"radio-browser":"@B:","internet-radio":"@I:"}.get(view)
        q=((live or "")+query).encode("ascii")
        if len(q)>64 or not 0<=offset<=65535:
            raise ValueError("query/offset out of bounds")
        if view!="catalog" and not live:
            if view not in ("favorites","history"):raise ValueError("invalid view")
            ids=self.profiles.get(self.profile_key,view)
            rows=[]
            for i in range(0,len(ids),8):rows.extend(self.lookup(ids[i:i+8]))
            for i,s in enumerate(rows):
                loc=self.profiles.locator(self.profile_key,s['id'])
                if loc:
                    if s['name']=='[Station unavailable]':rows[i]={**s,**loc,'unavailable':True}
                    else:s.update(view=loc['view'],query=loc['query'])
            rows=[s for s in rows if query.casefold() in (s["name"]+" "+s["genre"]).casefold()]
            return dict(offset=offset,total=len(rows),stations=rows[offset:offset+8])
        data=self.rpc(SEARCH,struct.pack("!H",offset)+q)
        page=self.parse_page(data,offset)
        if live and not page["stations"] and page["total"] in (65534,65535):
            page["state"]="pending" if page["total"]==65535 else "failed"
            page["total"]=0
        return page
    def search_all(self,query="",view="catalog",limit=500,cancel=None,progress=None,timeout=300):
        if not 1<=limit<=500:raise ValueError("desktop search limit must be 1..500")
        deadline=time.monotonic()+timeout
        def check():
            if cancel is not None and cancel.is_set():raise InterruptedError("Search cancelled")
            if time.monotonic()>deadline:raise TimeoutError("Directory search timed out")
        while True:
            check()
            p=self.search(query,0,view)
            if p.get("state")=="failed":raise ValueError("Directory failed; see gateway AXDIR log")
            if p.get("state")!="pending":break
            if progress:progress("Fetching live directory…")
            if cancel is not None:cancel.wait(1)
            else:time.sleep(1)
        total=p["total"];rows=list(p["stations"]);seen={r["id"] for r in rows}
        offset=len(rows)
        while offset<min(total,limit):
            check()
            p=self.search(query,offset,view)
            if p.get("state") or p["total"]!=total or not p["stations"]:raise ValueError("Directory snapshot changed; search again")
            for row in p["stations"]:
                if row["id"] in seen:raise ValueError("Duplicate station in directory snapshot; search again")
                seen.add(row["id"]);rows.append(row)
            offset+=len(p["stations"])
            if progress:progress(f"Loaded {min(offset,limit)} of {min(total,limit)} stations")
        if view in ("catalog","radio-browser","internet-radio"):
            for row in rows:row.update(view=view,query=query)
        return dict(total=total,stations=rows[:limit])
    def restore(self,sid,cancel=None):
        rows=self.lookup([sid])
        if rows[0]["name"]!="[Station unavailable]":return sid
        loc=self.profiles.locator(self.profile_key,sid)
        if not loc:raise ValueError("Station unavailable; search its directory again")
        # No URL injection or new server-side state. Re-query the original
        # directory, then try the saved station name if its rank changed.
        queries=[loc["query"]]
        if loc["name"] not in queries:queries.append(loc["name"][:61])
        for query in queries:
            rows=self.search_all(query,loc["view"],cancel=cancel)["stations"]
            if any(r["id"]==sid for r in rows):return sid
        raise ValueError("Saved station not found in its live directory")
    @staticmethod
    def parse_page(data,offset):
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
    def lookup(self,ids):
        if not 1<=len(ids)<=8:raise ValueError("lookup page size")
        rows=self.parse_page(self.rpc(LOOKUP,struct.pack("!"+"I"*len(ids),*ids)),0)["stations"]
        if [s["id"] for s in rows]!=list(ids):raise ValueError("lookup ID mismatch")
        return rows
    def favorite(self,sid,enabled=True,row=None):
        self.profiles.change(self.profile_key,sid,"favorites",enabled)
        if enabled and row:self.profiles.remember(self.profile_key,row,row.get("view","catalog"),row.get("query",""))
    def note_play(self,sid,row=None):
        self.profiles.change(self.profile_key,sid,"history")
        if row:self.profiles.remember(self.profile_key,row,row.get("view","catalog"),row.get("query",""))
    def route(self,sink,sid=0,stop=False):
        if stop:sid=0
        return struct.unpack("!I",self.rpc(ROUTE_SET,socket.inet_aton(sink)+struct.pack("!BI",2 if stop else 1,sid)))[0]
    def pcm_blocks(self,port=48722,stop=None,idle_timeout=3,paced=False):
        """Validated 44100 Hz stereo PCM; cancel promptly even inside a frame."""
        with socket.create_connection((self.host,port),self.timeout) as s:
            def read(n,timeout):
                # A short polling timeout is not a stream error. Keep partial
                # frames until the overall deadline, or cancel explicitly.
                deadline=time.monotonic()+timeout
                data=bytearray()
                while len(data)<n:
                    if stop is not None and stop.is_set():
                        raise InterruptedError("radio playback stopped")
                    remaining=deadline-time.monotonic()
                    if remaining<=0:raise TimeoutError("radio PCM receive timeout")
                    s.settimeout(min(0.25,remaining) if stop is not None else remaining)
                    try:part=s.recv(n-len(data))
                    except socket.timeout:continue
                    if not part:raise EOFError("radio gateway closed")
                    data.extend(part)
                return bytes(data)
            s.settimeout(self.timeout)
            s.sendall(packet(OPEN,1,b"",OPEN_PACED if paced else 0))
            h=read(HEADER.size,12)
            n=HEADER.unpack(h)[5]
            if n!=8:raise ValueError("unexpected PCM format length")
            if FORMAT.unpack(unpack_frame(h,read(n,12),OPEN,1))!=(44100,2,16,1,0):
                raise ValueError("unsupported PCM format")
            seq=2
            while stop is None or not stop.is_set():
                h=read(HEADER.size,idle_timeout)
                if HEADER.unpack(h)[5]!=1024:raise ValueError("bad PCM length")
                yield unpack_frame(h,read(1024,idle_timeout),PCM,seq)
                seq=(seq+1)&0xffffffff
    def capture_status(self,sink):
        data=self.rpc(CAPTURE_STATUS,socket.inet_aton(sink))
        sid,playing,depth,high,received,startup,active,delivered=CAPTURE_INFO.unpack(data)
        return dict(id=sid,playing=bool(playing),depth=depth,high=high,received=received,startup_drops=startup,active_drops=active,delivered=delivered)
    def now_playing(self,sink=None):
        data=self.rpc(NOW_PLAYING,socket.inet_aton(sink) if sink else b'')
        if len(data)<5:raise ValueError('invalid metadata reply')
        sid,enabled=struct.unpack_from('!IB',data)
        return dict(id=sid,enabled=bool(enabled),title=data[5:].decode('utf-8','replace'))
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
    q=sub.add_parser("search");q.add_argument("query",nargs="?",default="");q.add_argument("--offset",type=int,default=0);q.add_argument("--view",choices=("catalog","radio-browser","internet-radio","favorites","history"),default="catalog")
    f=sub.add_parser("favorite");f.add_argument("id",type=int);f.add_argument("--remove",action="store_true")
    t=sub.add_parser("select");t.add_argument("id",type=int)
    sub.add_parser("status")
    t=sub.add_parser("route");t.add_argument("sink");t.add_argument("id",type=int,nargs="?",default=0);t.add_argument("--stop",action="store_true")
    a=p.parse_args()
    c=ResourceClient(a.host,a.port)
    if a.cmd=="discover": result=discover(a.address,a.port)
    elif a.cmd=="describe": result=c.describe()
    elif a.cmd=="search": result=c.search(a.query,a.offset,a.view)
    elif a.cmd=="select": result=c.select(a.id)
    elif a.cmd=="favorite": c.favorite(a.id,not a.remove);result={"id":a.id,"favorite":not a.remove}
    elif a.cmd=="route": result={"queued":c.route(a.sink,a.id,a.stop),"sink":a.sink}
    else: result=c.status()
    print(json.dumps(result,indent=2))
if __name__=="__main__":
    main()
