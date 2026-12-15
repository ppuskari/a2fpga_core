#!/usr/bin/env python3
"""Operator-only Radio Browser import. Produces REVIEW candidates, never modifies a live catalog."""
import argparse, json, urllib.request, urllib.parse, zlib
from pathlib import Path
from a2xbus_radio_gateway import load_catalog
API="https://de1.api.radio-browser.info/json/stations/search"
def merge_candidates(base, entries):
    rows=list(base.values())
    used={e["id"] for e in rows}
    urls={e["url"] for e in rows}
    for e in entries:
        url=e.get("url_resolved") or e.get("url","")
        try:u=urllib.parse.urlsplit(url)
        except ValueError:continue
        if u.scheme!="https" or not u.hostname or u.username or u.password or url in urls:continue
        uid=e.get("stationuuid","")
        name=str(e.get("name","")).strip()
        if not uid or not name:continue
        # Stable high-bit namespace. Collision resolution preserves existing IDs.
        sid=0x80000000|(zlib.crc32(uid.encode())&0x7fffffff)
        while sid in used:sid=0x80000000|((sid+1)&0x7fffffff)
        tags=str(e.get("tags",""))
        rows.append(dict(id=sid,name=name[:128],genre=tags[:80],
            search=" ".join(str(e.get(k,"")) for k in ("country","state","language","tags"))[:512],
            bitrate=max(0,min(65535,int(e.get("bitrate",0) or 0))),url=url))
        used.add(sid);urls.add(url)
        if len(rows)>=65535:break
    return rows
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--base",default="radio_catalog.json")
    p.add_argument("--out",default="radio_catalog.REVIEW.json")
    p.add_argument("--name",default="")
    p.add_argument("--tag",default="")
    p.add_argument("--country",default="")
    p.add_argument("--limit",type=int,default=1000)
    p.add_argument("--input",help="offline Radio Browser JSON snapshot")
    a=p.parse_args()
    if not 1<=a.limit<=5000:p.error("limit must be 1..5000")
    if Path(a.base).resolve()==Path(a.out).resolve():p.error("output must differ from base")
    if a.input:raw=Path(a.input).read_bytes()
    else:
        q=urllib.parse.urlencode(dict(name=a.name,tag=a.tag,country=a.country,limit=a.limit,hidebroken="true",order="votes",reverse="true"))
        req=urllib.request.Request(API+"?"+q,headers={"User-Agent":"A2XBus-Radio-M10/1.0"})
        with urllib.request.urlopen(req,timeout=20) as resp:raw=resp.read(16*1024*1024+1)
    if len(raw)>16*1024*1024:raise ValueError("directory snapshot too large")
    entries=json.loads(raw)
    if not isinstance(entries,list):raise ValueError("not a station list")
    rows=merge_candidates(load_catalog(a.base),entries[:a.limit])
    with open(a.out,"x",encoding="utf-8") as f:json.dump(rows,f,indent=2,ensure_ascii=False)
    print(f"{len(rows)} candidates in {a.out}; REVIEW all new URLs before activating.")
    print("Use an isolated gateway with private-address egress blocked; public directory URLs and redirects are untrusted.")
if __name__=="__main__":main()
