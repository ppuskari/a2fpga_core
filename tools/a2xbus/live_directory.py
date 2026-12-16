"""A4 live directory adapters and bounded volatile query snapshots.

The gateway only fetches on explicit client search/browse. No profile writes,
background crawler, or persistent query history. Enable only on a gateway whose
outbound directory/decoder traffic is restricted from private/internal networks.
"""
import ipaddress
import json
import re
import socket
import threading
import time
import zlib
from urllib.parse import urlencode, urlsplit, urljoin, urlunsplit, parse_qsl
from urllib.request import Request, build_opener, HTTPRedirectHandler, ProxyHandler
from internet_radio_adapter import InternetRadioClient, RadioStation, RadioBrowserError, _looks_like_playlist, _first_playlist_entry, _TreeParser, _station_id, _extract_genres, _extract_station_metrics, _infer_codec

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

def open_public(url,timeout,accept,headers=None):
    check_dns(url)
    opener=build_opener(ProxyHandler({}),PublicRedirect())
    return opener.open(Request(url,headers={"User-Agent":USER_AGENT,"Accept":accept,**(headers or {})}),timeout=timeout)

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

def directory_url(url):
    """Only follow same-site HTTPS directory continuation links, not streams."""
    p=urlsplit(url)
    if p.scheme!="https" or p.hostname not in ("www.internet-radio.com","internet-radio.com") or p.port not in (None,443) or p.username or p.password or p.fragment:
        raise ValueError("untrusted Internet-Radio pagination URL")
    return url

def modern_directory(html,page_url):
    parser=_TreeParser()
    parser.feed(html);parser.close()
    rows=[];seen=set();next_url=None;next_target=None
    for node in parser.root.iter_nodes():
        attrs=node.attrs
        url=attrs.get("data-stream-url","").strip()
        if url:
            try:url=public_url(urljoin(page_url,url))
            except ValueError:continue
            # The semicolon is part of Shoutcast URLs and proxy mount queries.
            # Preserve it exactly, rather than stripping it as punctuation.
            if url in seen:continue
            name=attrs.get("data-title","").strip()
            if not name:
                name=re.sub(r"^Play\s+","",attrs.get("aria-label","").strip(),flags=re.I)
            if not name:continue
            block=node
            while block.parent is not None and block.tag!="tr":block=block.parent
            if block.tag!="tr":block=node
            tags=next((g for n in block.iter_nodes() for g in [_extract_genres(n.own_text())] if g),"") or _extract_genres(block.text())
            listeners,rate=_extract_station_metrics(block)
            for k in ("data-bitrate","data-kbps"):
                raw=attrs.get(k,"")
                if raw.isdigit():rate=int(raw);break
            rows.append(RadioStation(stationuuid=_station_id(url),name=name,url=url,url_resolved="",tags=tags,bitrate=rate,clickcount=listeners,codec=_infer_codec(block.text(),url),lastcheckok=True))
            seen.add(url)
        # HTMX accepts hx-* and data-hx-* equivalently. Only the site's
        # advertised load-more GET is used; never manufacture an API endpoint.
        hx=lambda k:attrs.get("hx-"+k) or attrs.get("data-hx-"+k) or ""
        target=hx("target")
        if not target:
            parent=node.parent
            while parent is not None and parent.tag!="document":
                target=parent.attrs.get("hx-target") or parent.attrs.get("data-hx-target") or ""
                if target:break
                parent=parent.parent
        in_more=False
        parent=node
        while parent is not None:
            if parent.attrs.get("id")=="load-more-row":in_more=True;break
            parent=parent.parent
        get=hx("get")
        if get and (target=="#load-more-row" or in_more):
            candidate=directory_url(urljoin(page_url,get))
            vals=hx("vals")
            if vals:
                # Only literal GET parameters, no JS evaluation.
                extra=json.loads(vals)
                if not isinstance(extra,dict) or any(not isinstance(v,(str,int,float,bool)) for v in extra.values()):
                    raise ValueError("unsupported HTMX pagination parameters")
                parts=urlsplit(candidate);params=dict(parse_qsl(parts.query,keep_blank_values=True));params.update(extra)
                candidate=urlunsplit(parts._replace(query=urlencode(params)))
            next_url=candidate;next_target="load-more-row"
    return rows,next_url,next_target

class SafeInternetRadioClient(InternetRadioClient):
    def _fetch_page(self,url,htmx=False,current_url=None):
        directory_url(url)
        now=time.monotonic()
        key=(url,htmx,current_url)
        cached=self._page_cache.get(key)
        if cached and now-cached[0]<=self.page_cache_seconds:return cached[1]
        delay=self.minimum_request_interval-(now-self._last_request_at)
        if delay>0:time.sleep(delay)
        headers={"HX-Request":"true","HX-Target":"load-more-row","HX-Current-URL":current_url} if htmx else {}
        with open_public(url,self.timeout,"text/html,application/xhtml+xml",headers) as resp:
            final=directory_url(resp.geturl())
            raw=resp.read(2000001)
            charset=resp.headers.get_content_charset() or "utf-8"
        if len(raw)>2000000:raise ValueError("directory page too large")
        self._last_request_at=time.monotonic()
        result=(raw.decode(charset,errors="replace"),final)
        if len(self._page_cache)>=16:self._page_cache.pop(next(iter(self._page_cache)))
        self._page_cache[key]=(self._last_request_at,result)
        return result
    def _request_html(self,url):
        return self._fetch_page(url)[0]
    def parse_directory_page(self,html_text,*,page_url=None):
        rows,_,_=modern_directory(html_text,page_url or self.directory_root)
        return rows or super().parse_directory_page(html_text,page_url=page_url)
    def search(self,*,name="",tag="",countrycode="",limit=50,order="listeners",reverse=True):
        query=" ".join(x.strip() for x in (name,tag) if x.strip())
        limit=max(1,min(500,int(limit)))
        first=self._search_url(query or "all",1)
        html,final=self._fetch_page(first)
        rows,next_url,_=modern_directory(html,final)
        if not rows:
            old=super().parse_directory_page(html,page_url=final)
            if old:return super().search(name=name,tag=tag,limit=limit)
            # Empty browse may now be served by the homepage instead of
            # the old all search. Do not invent an undocumented API.
            if not query:
                html,final=self._fetch_page(self.directory_root+"/")
                rows,next_url,_=modern_directory(html,final)
            if not rows:
                if re.search(r"\b(?:no (?:matching )?(?:radio )?stations(?: found)?|0 live)\b",html,re.I):
                    return []
                raise RadioBrowserError("Internet-Radio HTML: no recognized station rows (layout or empty-search route changed)")
        out=[];seen=set();visited=set();page=1;initial=final
        while True:
            added=0
            for station in rows:
                if station.stationuuid in seen:continue
                seen.add(station.stationuuid);out.append(station);added+=1
                if len(out)>=limit:break
            print(f"AXDIR internet-radio PAGE={page} ROWS={len(rows)} TOTAL={len(out)} MORE={int(bool(next_url))}",flush=True)
            if len(out)>=limit or not next_url or not added or page>=25:break
            if next_url in visited:raise RadioBrowserError("Internet-Radio repeated continuation URL")
            visited.add(next_url)
            html,final=self._fetch_page(next_url,True,initial)
            rows,next_url,_=modern_directory(html,final)
            page+=1
            if not rows and next_url:raise RadioBrowserError("Internet-Radio continuation has no recognized station rows")
        return out[:limit]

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
