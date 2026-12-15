#!/usr/bin/env python3
"""Merge operator-provided Internet-Radio.com stream links/playlists or authorized CSV export.
No directory crawling or network requests; does not overwrite a running catalog.
"""
import argparse, csv, ipaddress, json, re, zlib
from pathlib import Path
from urllib.parse import urlsplit
from a2xbus_radio_gateway import load_catalog

MAX_BYTES=16*1024*1024
SOURCE="internet-radio.com"

def read_file(path):
    with open(path,"rb") as f:
        raw=f.read(MAX_BYTES+1)
    if len(raw)>MAX_BYTES:raise ValueError("input too large")
    return raw.decode("utf-8-sig",errors="strict")

def parse_playlist(text, default_name="", genre=""):
    # PLS has numbered FileN/TitleN pairs; M3U has optional EXTINF labels.
    if text.lstrip().lower().startswith("[playlist]"):
        entries={}
        for line in text.splitlines():
            m=re.match(r"^\s*(File|Title)(\d+)\s*=\s*(.*?)\s*$",line,re.I)
            if m:entries.setdefault(int(m[2]),{})[m[1].lower()]=m[3]
        return [dict(url=e["file"],name=default_name or e.get("title",""),genre=genre)
                for _,e in sorted(entries.items()) if e.get("file")]
    result=[];name=""
    for line in text.splitlines():
        line=line.strip()
        if line.upper().startswith("#EXTINF:"):
            name=line.partition(",")[2].strip()
        elif line and not line.startswith("#"):
            result.append(dict(url=line,name=default_name or name,genre=genre))
            name=""
    return result

def normalized_url(raw, allow_http=False):
    raw=str(raw).strip()
    if len(raw)>2048 or any(c.isspace() or ord(c)<32 or ord(c)==127 for c in raw):raise ValueError("invalid URL")
    u=urlsplit(raw)
    if u.scheme not in (("https","http") if allow_http else ("https",)) or not u.hostname or u.username or u.password or u.fragment:
        raise ValueError("URL must be HTTP(S), without credentials or fragment; HTTP requires --allow-http")
    if u.port is not None and not 1<=u.port<=65535:raise ValueError("invalid port")
    host=u.hostname.rstrip(".").lower()
    if host=="localhost" or host.endswith((".localhost",".local",".internal")) or "." not in host and ":" not in host:
        raise ValueError("local hostname")
    try:addr=ipaddress.ip_address(host)
    except ValueError:pass
    else:
        if not addr.is_global:raise ValueError("non-public IP")
    # DNS/redirect safety must be enforced by decoder egress policy.
    if u.path.lower().endswith((".m3u",".m3u8",".pls")):
        raise ValueError("playlist URL: supply resolved audio stream or downloaded playlist")
    return raw

def merge(base,entries,allow_http=False):
    rows=list(base.values());used={s["id"] for s in rows};urls={s["url"] for s in rows}
    added=skipped=0
    for e in entries:
        if len(rows)>=65535:raise ValueError("catalog exceeds 16-bit search capacity")
        try:
            url=normalized_url(e.get("url",""),allow_http)
            if url in urls:skipped+=1;continue
            name=str(e.get("name","")).strip() or urlsplit(url).hostname
            genre=str(e.get("genre","")).strip()
            bitrate=int(e.get("bitrate",0) or 0)
            if not 0<=bitrate<=65535:raise ValueError("invalid bitrate")
        except (ValueError,TypeError) as exc:
            print(f"SKIP entry {added+skipped+1}: {exc}")
            skipped+=1;continue
        # Distinct namespace from curated low IDs and Radio Browser high-bit IDs.
        sid=0x40000000|(zlib.crc32((SOURCE+"\0"+url).encode())&0x3fffffff)
        while sid in used:sid=0x40000000|((sid+1)&0x3fffffff)
        search=" ".join((SOURCE,str(e.get("country","")),str(e.get("language","")),genre))[:512]
        rows.append(dict(id=sid,name=name[:128],genre=genre[:80],bitrate=bitrate,url=url,search=search))
        used.add(sid);urls.add(url);added+=1
    return rows,added,skipped

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--base",default="radio_catalog.json")
    p.add_argument("--out",default="radio_catalog.INTERNET-RADIO.REVIEW.json")
    p.add_argument("--playlist",action="append",default=[],help="local .m3u/.pls file, repeatable")
    p.add_argument("--csv",action="append",default=[],help="authorized CSV export with url,name,genre,bitrate,country,language columns")
    p.add_argument("--url",action="append",default=[],help="direct stream URL copied from station's external-player link")
    p.add_argument("--name",default="")
    p.add_argument("--genre",default="")
    p.add_argument("--bitrate",type=int,default=0)
    p.add_argument("--allow-http",action="store_true")
    a=p.parse_args()
    if not(a.playlist or a.csv or a.url):p.error("provide --playlist, --csv or --url")
    if Path(a.base).resolve()==Path(a.out).resolve():p.error("output must differ from base")
    entries=[dict(url=u,name=a.name,genre=a.genre,bitrate=a.bitrate) for u in a.url]
    for f in a.playlist:
        for e in parse_playlist(read_file(f),a.name,a.genre):
            e["bitrate"]=a.bitrate;entries.append(e)
    for f in a.csv:
        entries.extend(csv.DictReader(read_file(f).splitlines()))
    rows,added,skipped=merge(load_catalog(a.base),entries,a.allow_http)
    if not added:raise SystemExit("No new valid streams; catalog unchanged.")
    with open(a.out,"x",encoding="utf-8") as f:json.dump(rows,f,indent=2,ensure_ascii=False)
    print(f"{added} new stations, {skipped} skipped, {len(rows)} total: {a.out}")
    print("Review and authorize all streams before use. Block decoder egress to private/internal addresses including redirects.")
if __name__=="__main__":main()
