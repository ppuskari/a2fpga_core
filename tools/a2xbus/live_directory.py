"""A4 live directory adapters and bounded volatile query snapshots.

The gateway only fetches on explicit client search/browse. No profile writes,
background crawler, or persistent query history. Enable only on a gateway whose
outbound directory/decoder traffic is restricted from private/internal networks.
"""
import ipaddress
import json
import socket
import threading
import time
import zlib
from urllib.parse import urlencode, urlsplit, urljoin
from urllib.request import Request, build_opener, HTTPRedirectHandler, ProxyHandler
from internet_radio_adapter import InternetRadioClient, RadioStation, RadioBrowserError, _looks_like_playlist, _first_playlist_entry

LIMIT=500
PENDING=65535
FAILED=65534
PROVIDERS={"B":"radio-browser","I":"internet-radio"}
USER_AGENT="A2XBus-Radio/1.0 (user-initiated directory search)"
MAX_JSON=4*1024*1024
MAX_MANIFEST=256000

def public_url(url):
    """Reject obvious unsafe destinations; network-level egress is mandatory
    against rebinding and nested decoder redirects. No arbitrary client URLs."""
    if not isinstance(url,str) or len(url)>2048 or any(c.isspace() or ord(c)<32 for c in url):
        raise ValueError("invalid stream URL")
    p=urlsplit(url)
    if p.scheme not in ("http","https") or not p.hostname or p.username or p.password or p.fragment:
        raise ValueError("invalid HTTP(S) URL")
    host=p.hostname.rstrip(".").lower()
    if host=="localhost" or host.endswith((".localhost",".local",".internal")):
        raise ValueError("private destination")
    try:a=ipaddress.ip_address(host)
    except ValueError:
        if "." not in host:raise ValueError("invalid public hostname")
    else:
        if not a.is_global:raise ValueError("private destination")
    return url

def check_dns(url):
    p=urlsplit(public_url(url))
    ips=socket.getaddrinfo(p.hostname,p.port or (443 if p.scheme=="https" else 80),type=socket.SOCK_STREAM)
    if not ips or any(not ipaddress.ip_address(x[4][0]).is_global for x in ips):
        raise ValueError("stream resolves to non-public address")
    return url

class PublicRedirect(HTTPRedirectHandler):
    def redirect_request(self,req,fp,code,msg,headers,newurl):
        check_dns(newurl)
        return super().redirect_request(req,fp,code,msg,headers,newurl)

def open_public(url,timeout,accept):
    check_dns(url)
    opener=build_opener(ProxyHandler({}),PublicRedirect())
    return opener.open(Request(url,headers={"User-Agent":USER_AGENT,"Accept":accept}),timeout=timeout)

def resolve_stream(row):
    url=check_dns(row["url"])
    # Follow playlist links only at tune time; do not hit all 500 stream hosts.
    for _ in range(3):
        if not _looks_like_playlist(url):return url
        with open_public(url,3,"audio/x-scpls,audio/x-mpegurl,audio/*,*/*;q=0.5") as resp:
            final=check_dns(resp.geturl())
            content=resp.headers.get_content_type().lower()
            if content.startswith("audio/") and content not in ("audio/x-scpls","audio/x-mpegurl","audio/mpegurl","audio/vnd.apple.mpegurl"):
                return final
            raw=resp.read(MAX_MANIFEST+1)
            if len(raw)>MAX_MANIFEST:raise ValueError("oversized playlist")
        body=raw.decode("utf-8-sig",errors="replace")
        if "#EXT-X-" in body:return final # HLS handled by FFmpeg with restricted protocols
        entry=_first_playlist_entry(body)
        if not entry:raise ValueError("playlist has no stream")
        url=check_dns(urljoin(final,entry))
    if _looks_like_playlist(url):raise ValueError("playlist nesting limit")
    return url

class RadioBrowserProvider:
    def __init__(self,root="https://de1.api.radio-browser.info"):
        self.root=root.rstrip("/")
    def request(self,**params):
        url=self.root+"/json/stations/search?"+urlencode(dict(hidebroken="true",order="clickcount",reverse="true",limit=LIMIT,**params))
        with open_public(url,10,"application/json") as resp:
            raw=resp.read(MAX_JSON+1)
        if len(raw)>MAX_JSON:raise ValueError("directory response too large")
        rows=json.loads(raw)
        if not isinstance(rows,list):raise ValueError("invalid Radio Browser response")
        return [RadioStation.from_api(r) for r in rows if isinstance(r,dict)]
    def search(self,query,limit=LIMIT):
        if not query:return self.request()[:limit]
        # Name OR genre search, not name AND genre. Explicit prefixes optionally
        # narrow query semantics. Merge results without hitting stream servers.
        if query.startswith("genre:"):return self.request(tag=query[6:].strip())[:limit]
        if query.startswith("name:"):return self.request(name=query[5:].strip())[:limit]
        results={}
        for field in ("name","tag"):
            for s in self.request(**{field:query}):
                if s.stationuuid and s.best_url:results.setdefault(s.stationuuid,s)
        return sorted(results.values(),key=lambda s:(s.clickcount,s.votes),reverse=True)[:limit]

class SafeInternetRadioClient(InternetRadioClient):
    # Reuse the original parser and pagination, but fetch through guarded
    # HTTP(S) transport with normal certificate verification.
    def _request_html(self,url):
        now=time.monotonic()
        cached=self._page_cache.get(url)
        if cached and now-cached[0]<=self.page_cache_seconds:return cached[1]
        delay=self.minimum_request_interval-(now-self._last_request_at)
        if delay>0:time.sleep(delay)
        with open_public(url,self.timeout,"text/html,application/xhtml+xml") as resp:
            raw=resp.read(2000001)
            charset=resp.headers.get_content_charset() or "utf-8"
        if len(raw)>2000000:raise ValueError("directory page too large")
        self._last_request_at=time.monotonic()
        html=raw.decode(charset,errors="replace")
        if len(self._page_cache)>=16:self._page_cache.pop(next(iter(self._page_cache)))
        self._page_cache[url]=(self._last_request_at,html)
        return html

class InternetRadioProvider:
    def __init__(self):
        self.client=SafeInternetRadioClient(user_agent=USER_AGENT,timeout=8,minimum_request_interval=1.0)
        self.lock=threading.Lock()
    def search(self,query,limit=LIMIT):
        # One request sequence at a time, including the prior IIgs rate limit.
        with self.lock:return self.client.search(name=query,limit=limit)

def station_row(provider,s):
    url=public_url(s.best_url)
    if not s.name.strip() or not s.stationuuid:raise ValueError("station missing identity")
    if provider=="B":
        sid=0x80000000|(zlib.crc32(s.stationuuid.encode())&0x7fffffff)
    else:
        sid=0x40000000|(zlib.crc32(("internet-radio.com\0"+url).encode())&0x3fffffff)
    return dict(id=sid,name=s.name[:128],genre=s.tags[:80],bitrate=max(0,min(65535,s.bitrate)),url=url,
                search=" ".join((PROVIDERS[provider],s.country,s.language,s.tags))[:512],live=True)

class LiveDirectory:
    def __init__(self,providers,base,ttl=120,registry_limit=16384):
        self.providers=providers
        self.base=base
        self.ttl=ttl
        self.registry_limit=registry_limit
        self.lock=threading.Lock()
        self.jobs={}
        self.registry={}
        self.urls={v["url"]:k for k,v in base.items()}
        self.workers=threading.BoundedSemaphore(2)
    def get(self,sid):
        with self.lock:return self.registry.get(sid)
    def page(self,provider,query,offset,size):
        if provider not in self.providers:return FAILED,[]
        key=(provider,query.strip().casefold())
        now=time.monotonic()
        with self.lock:
            job=self.jobs.get(key)
            if job is None or (job["status"]!=PENDING and now-job["time"]>self.ttl and offset==0):
                if not self.workers.acquire(blocking=False):return PENDING,[]
                # Completed queries expire; never remove an active worker.
                for k,j in list(self.jobs.items()):
                    if j["status"]!=PENDING and now-j["time"]>self.ttl:del self.jobs[k]
                if len(self.jobs)>=16:
                    old=min((k for k,j in self.jobs.items() if j["status"]!=PENDING),key=lambda k:self.jobs[k]["time"],default=None)
                    if old is None:self.workers.release();return PENDING,[]
                    del self.jobs[old]
                job=dict(status=PENDING,time=now,rows=[])
                self.jobs[key]=job
                try:threading.Thread(target=self.run,args=(key,job),daemon=True).start()
                except RuntimeError:
                    self.workers.release();job["status"]=FAILED
                return job["status"],[]
            if job["status"] in (PENDING,FAILED):return job["status"],[]
            return len(job["rows"]),job["rows"][offset:offset+size]
    def run(self,key,job):
        provider,query=key
        try:
            candidates=self.providers[provider].search(query,LIMIT)
            rows=[];seen=set()
            with self.lock:
                for station in candidates[:LIMIT]:
                    try:r=station_row(provider,station)
                    except (ValueError,TypeError,AttributeError):continue
                    sid=self.urls.get(r["url"],r["id"])
                    old=self.base.get(sid) or self.registry.get(sid)
                    if old is not None and old["url"]!=r["url"]:continue # collision: never alias an unrelated station
                    if old is None:
                        if len(self.registry)>=self.registry_limit:raise ValueError("live resource registry full; restart gateway")
                        self.registry[sid]=r;self.urls[r["url"]]=sid
                        old=r
                    if sid not in seen:rows.append(old);seen.add(sid)
                job.update(status=0,rows=rows,time=time.monotonic())
            print(f"AXDIR {PROVIDERS[provider]} RESULTS={len(rows)}",flush=True)
        except Exception as exc:
            with self.lock:job.update(status=FAILED,rows=[],time=time.monotonic())
            print(f"AXDIR {PROVIDERS[provider]} FAILED {type(exc).__name__}: {exc}",flush=True)
        finally:self.workers.release()
