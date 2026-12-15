# Adapted from Petars-Ensoniq-Streamer provider/petar_ensoniq_stream/internet_radio.py blob be295c9e0f301b8be05ff0df3fcfbdbdf7279bd4
# TLS verification is never disabled. A4 uses directory parsing only; stream resolution is isolated in live_directory.py.
from __future__ import annotations

import hashlib
import html as html_module
import logging
import re
import ssl
import threading
import time
from dataclasses import dataclass, field
from html.parser import HTMLParser
from typing import Iterable
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urlencode, urljoin, urlparse
from urllib.request import Request, urlopen

from dataclasses import asdict
from typing import Any

class RadioBrowserError(RuntimeError):
    """Radio Browser could not complete an API request."""


@dataclass(frozen=True, slots=True)
class RadioStation:
    stationuuid: str
    name: str
    url: str
    url_resolved: str
    homepage: str = ""
    favicon: str = ""
    tags: str = ""
    country: str = ""
    countrycode: str = ""
    state: str = ""
    language: str = ""
    codec: str = ""
    bitrate: int = 0
    hls: bool = False
    votes: int = 0
    clickcount: int = 0
    lastcheckok: bool = False

    @classmethod
    def from_api(cls, value: dict[str, Any]) -> "RadioStation":
        def text(name: str) -> str:
            raw = value.get(name, "")
            return "" if raw is None else str(raw).strip()

        def number(name: str) -> int:
            try:
                return int(value.get(name, 0) or 0)
            except (TypeError, ValueError):
                return 0

        return cls(
            stationuuid=text("stationuuid"),
            name=text("name") or "Unnamed station",
            url=text("url"),
            url_resolved=text("url_resolved"),
            homepage=text("homepage"),
            favicon=text("favicon"),
            tags=text("tags"),
            country=text("country"),
            countrycode=text("countrycode").upper(),
            state=text("state"),
            language=text("language"),
            codec=text("codec"),
            bitrate=number("bitrate"),
            hls=bool(number("hls")),
            votes=number("votes"),
            clickcount=number("clickcount"),
            lastcheckok=bool(number("lastcheckok")),
        )

    def to_dict(self) -> dict[str, object]:
        return asdict(self)

    @property
    def best_url(self) -> str:
        return self.url_resolved or self.url





LOGGER = logging.getLogger(__name__)
DEFAULT_DIRECTORY_ROOT = "https://www.internet-radio.com"
PAGE_CACHE_SECONDS = 120.0
MAX_HTML_BYTES = 2_000_000
MAX_PLAYLIST_BYTES = 256_000
RETRYABLE_HTTP_STATUS = {408, 425, 429, 500, 502, 503, 504}


@dataclass(slots=True)
class _Node:
    tag: str
    attrs: dict[str, str]
    parent: "_Node | None" = None
    children: list["_Node"] = field(default_factory=list)
    data: list[str] = field(default_factory=list)

    def iter_nodes(self) -> Iterable["_Node"]:
        yield self
        for child in self.children:
            yield from child.iter_nodes()

    def text(self) -> str:
        parts: list[str] = []
        for node in self.iter_nodes():
            parts.extend(node.data)
        return _clean_text(" ".join(parts))

    def own_text(self) -> str:
        """Return only text directly owned by this element.

        Internet-Radio.com changes the station-card layout periodically.
        Keeping direct text separate from descendant text lets metric parsing
        prefer the smallest labelled widget instead of flattening an entire
        card and accidentally associating one label with another value.
        """
        return _clean_text(" ".join(self.data))

    def descendants(self, *tags: str) -> list["_Node"]:
        wanted = set(tags)
        return [
            node
            for node in self.iter_nodes()
            if node is not self and node.tag in wanted
        ]


class _TreeParser(HTMLParser):
    _VOID_TAGS = {
        "area",
        "base",
        "br",
        "col",
        "embed",
        "hr",
        "img",
        "input",
        "link",
        "meta",
        "param",
        "source",
        "track",
        "wbr",
    }

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.root = _Node("document", {})
        self.stack: list[_Node] = [self.root]

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        tag = tag.lower()
        node = _Node(
            tag,
            {name.lower(): value or "" for name, value in attrs},
            self.stack[-1],
        )
        self.stack[-1].children.append(node)
        if tag not in self._VOID_TAGS:
            self.stack.append(node)

    def handle_startendtag(
        self,
        tag: str,
        attrs: list[tuple[str, str | None]],
    ) -> None:
        self.handle_starttag(tag, attrs)
        if tag.lower() not in self._VOID_TAGS:
            self.handle_endtag(tag)

    def handle_endtag(self, tag: str) -> None:
        tag = tag.lower()
        for index in range(len(self.stack) - 1, 0, -1):
            if self.stack[index].tag == tag:
                del self.stack[index:]
                return

    def handle_data(self, data: str) -> None:
        if data:
            self.stack[-1].data.append(data)


class InternetRadioClient:
    """Read public station listings from Internet-Radio.com.

    Internet-Radio.com does not currently publish a documented station-search
    API. This adapter therefore reads the same public HTML directory pages a
    browser sees, caches them, and extracts the site's public PLS/M3U links. It
    deliberately performs only user-initiated, low-rate directory requests.
    """

    directory_name = "Internet-Radio.com"
    source_label = "Internet-Radio.com"
    supports_country_code = False

    def __init__(
        self,
        directory_root: str = DEFAULT_DIRECTORY_ROOT,
        *,
        user_agent: str = "PetarsEnsoniqStreamProvider/0.5.0-profiles",
        timeout: float = 12.0,
        page_cache_seconds: float = PAGE_CACHE_SECONDS,
        minimum_request_interval: float = 1.0,
    ) -> None:
        self.directory_root = directory_root.rstrip("/")
        self.user_agent = user_agent
        self.timeout = timeout
        self.page_cache_seconds = max(0.0, page_cache_seconds)
        self.minimum_request_interval = max(0.0, minimum_request_interval)
        self._lock = threading.RLock()
        self._station_cache: dict[str, RadioStation] = {}
        self._resolved_stream_cache: dict[str, str] = {}
        self._page_cache: dict[str, tuple[float, str]] = {}
        self._last_request_at = 0.0

    def search(
        self,
        *,
        name: str = "",
        tag: str = "",
        countrycode: str = "",
        limit: int = 50,
        order: str = "listeners",
        reverse: bool = True,
    ) -> list[RadioStation]:
        del countrycode, order, reverse
        limit = max(1, min(int(limit), 500))
        query = " ".join(part.strip() for part in (name, tag) if part.strip())
        if not query:
            query = "all"

        stations: list[RadioStation] = []
        seen: set[str] = set()
        max_pages = max(1, min(25, (limit + 19) // 20))
        for page_number in range(1, max_pages + 1):
            page_url = self._search_url(query, page_number)
            page_html = self._request_html(page_url)
            page_stations = self.parse_directory_page(page_html, page_url=page_url)
            added = 0
            for station in page_stations:
                if station.stationuuid in seen:
                    continue
                seen.add(station.stationuuid)
                stations.append(station)
                added += 1
                if len(stations) >= limit:
                    break
            if len(stations) >= limit or added == 0 :
                break

        return stations[:limit]

    def top_clicked(
        self,
        *,
        limit: int = 50,
        countrycode: str = "",
    ) -> list[RadioStation]:
        del countrycode
        return self.search(name="all", limit=limit)

    def station_for_tune(self, stationuuid: str) -> RadioStation:
        stationuuid = stationuuid.strip()
        if not stationuuid:
            raise RadioBrowserError("Internet-Radio.com station ID is empty")
        with self._lock:
            station = self._station_cache.get(stationuuid)
        if station is None:
            raise RadioBrowserError(
                "Internet-Radio.com station is no longer in the page cache; "
                "run the search again"
            )
        return station

    def cached_station(self, stationuuid: str) -> RadioStation | None:
        with self._lock:
            return self._station_cache.get(stationuuid.strip())

    def cached_search(
        self,
        *,
        name: str = "",
        tag: str = "",
        countrycode: str = "",
        limit: int = 50,
    ) -> list[RadioStation]:
        del countrycode
        terms = [part.strip().casefold() for part in (name, tag) if part.strip()]
        limit = max(1, min(int(limit), 100))
        with self._lock:
            stations = list(self._station_cache.values())

        def matches(station: RadioStation) -> bool:
            haystack = f"{station.name} {station.tags}".casefold()
            return bool(station.best_url) and all(term in haystack for term in terms)

        filtered = [station for station in stations if matches(station)]
        filtered.sort(
            key=lambda station: (
                station.clickcount,
                station.bitrate,
                station.name.casefold(),
            ),
            reverse=True,
        )
        return filtered[:limit]

    def resolve_play_url(self, station: RadioStation) -> str:
        with self._lock:
            cached = self._resolved_stream_cache.get(station.stationuuid)
        if cached:
            return cached

        source_url = station.best_url
        if not source_url:
            raise RadioBrowserError(
                "Internet-Radio.com station has no public playlist URL"
            )
        resolved = self._resolve_playlist(source_url, depth=0)
        # Do not permanently cache an unresolved PLS/M3U URL after a transient
        # manifest failure.  A later station retry should attempt resolution
        # again rather than feeding the same playlist document to FFmpeg.
        if resolved != source_url or not _looks_like_playlist(resolved):
            with self._lock:
                self._resolved_stream_cache[station.stationuuid] = resolved
        return resolved

    def parse_directory_page(
        self,
        html_text: str,
        *,
        page_url: str | None = None,
    ) -> list[RadioStation]:
        parser = _TreeParser()
        parser.feed(html_text)
        parser.close()
        stations = self._parse_dom(parser.root, page_url or self.directory_root)
        if stations:
            return stations
        return self._parse_sequential(html_text, page_url or self.directory_root)

    def _parse_dom(self, root: _Node, page_url: str) -> list[RadioStation]:
        playlist_anchors = [
            node
            for node in root.iter_nodes()
            if node.tag == "a" and self._playlist_source(node.attrs.get("href", ""))
        ]
        candidate_nodes: list[_Node] = []
        candidate_ids: set[int] = set()
        for anchor in playlist_anchors:
            node = anchor.parent
            while node is not None and node is not root:
                headings = node.descendants("h2", "h3", "h4", "h5")
                playlists = [
                    item
                    for item in node.descendants("a")
                    if self._playlist_source(item.attrs.get("href", ""))
                ]
                if len(headings) == 1 and 1 <= len(playlists) <= 4:
                    if id(node) not in candidate_ids:
                        candidate_ids.add(id(node))
                        candidate_nodes.append(node)
                    break
                node = node.parent

        stations: list[RadioStation] = []
        seen: set[str] = set()
        for block in candidate_nodes:
            station = self._station_from_block(block, page_url)
            if station is None or station.stationuuid in seen:
                continue
            seen.add(station.stationuuid)
            stations.append(station)
        return stations

    def _station_from_block(self, block: _Node, page_url: str) -> RadioStation | None:
        headings = block.descendants("h2", "h3", "h4", "h5")
        if not headings:
            return None
        name = headings[0].text()
        if not name:
            return None

        anchors = block.descendants("a")
        playlist_links = [
            anchor.attrs.get("href", "")
            for anchor in anchors
            if self._playlist_source(anchor.attrs.get("href", ""))
        ]
        source_url = self._best_playlist_source(playlist_links)
        if not source_url:
            return None
        source_url = urljoin(page_url, source_url)

        homepage = ""
        for anchor in anchors:
            href = anchor.attrs.get("href", "").strip()
            if not href:
                continue
            absolute = urljoin(page_url, href)
            parsed = urlparse(absolute)
            if parsed.scheme not in {"http", "https"}:
                continue
            if parsed.netloc.casefold().endswith("internet-radio.com"):
                continue
            if absolute == source_url:
                continue
            homepage = absolute
            break

        block_text = block.text()
        tags = _extract_genres(block_text)
        listeners, bitrate = _extract_station_metrics(block)
        codec = _infer_codec(block_text, source_url)
        stationuuid = _station_id(source_url)
        return RadioStation(
            stationuuid=stationuuid,
            name=name,
            url=source_url,
            url_resolved="",
            homepage=homepage,
            tags=tags,
            codec=codec,
            bitrate=bitrate,
            clickcount=listeners,
            lastcheckok=True,
        )

    def _parse_sequential(self, html_text: str, page_url: str) -> list[RadioStation]:
        """Fallback for directory layout changes that defeat the DOM grouping."""
        parser = _LinearParser(self)
        parser.feed(html_text)
        parser.close()
        stations: list[RadioStation] = []
        for item in parser.items:
            source_url = self._best_playlist_source(item.playlist_links)
            if not item.name or not source_url:
                continue
            source_url = urljoin(page_url, source_url)
            stations.append(
                RadioStation(
                    stationuuid=_station_id(source_url),
                    name=item.name,
                    url=source_url,
                    url_resolved="",
                    homepage=item.homepage,
                    tags=_extract_genres(item.text),
                    codec=_infer_codec(item.text, source_url),
                    bitrate=_extract_station_metrics_text(item.text)[1],
                    clickcount=_extract_station_metrics_text(item.text)[0],
                    lastcheckok=True,
                )
            )
        return stations

    def _best_playlist_source(self, links: Iterable[str]) -> str:
        candidates: list[tuple[int, str]] = []
        for link in links:
            source = self._playlist_source(link)
            if not source:
                continue
            path = urlparse(source).path.casefold()
            priority = 0
            if path.endswith((".m3u", ".m3u8")):
                priority = 3
            elif path.endswith(".pls") or "listen.pls" in source.casefold():
                priority = 2
            else:
                priority = 1
            candidates.append((priority, source))
        if not candidates:
            return ""
        candidates.sort(key=lambda item: item[0], reverse=True)
        return candidates[0][1]

    def _playlist_source(self, href: str) -> str:
        if not href:
            return ""
        absolute = urljoin(self.directory_root + "/", html_module.unescape(href))
        parsed = urlparse(absolute)
        if "/servers/tools/playlistgenerator/" in parsed.path:
            source = parse_qs(parsed.query).get("u", [""])[0].strip()
            return html_module.unescape(source)
        lower = absolute.casefold()
        if lower.endswith((".pls", ".m3u", ".m3u8")) or "listen.pls" in lower:
            return absolute
        return ""

    def _search_url(self, query: str, page_number: int) -> str:
        params: dict[str, str] = {"radio": query}
        if page_number > 1:
            params["page"] = f"/page{page_number}"
        return f"{self.directory_root}/search/?{urlencode(params)}"

    def _request_html(self, url: str) -> str:
        now = time.monotonic()
        with self._lock:
            cached = self._page_cache.get(url)
            if cached and now - cached[0] <= self.page_cache_seconds:
                return cached[1]
            delay = self.minimum_request_interval - (now - self._last_request_at)
        if delay > 0:
            time.sleep(delay)

        request = Request(
            url,
            headers={
                "User-Agent": self.user_agent,
                "Accept": "text/html,application/xhtml+xml",
                "Accept-Language": "en-US,en;q=0.8",
            },
        )
        try:
            with urlopen(request, timeout=self.timeout) as response:
                data = response.read(MAX_HTML_BYTES + 1)
                content_type = response.headers.get_content_charset() or "utf-8"
        except HTTPError as exc:
            if exc.code in RETRYABLE_HTTP_STATUS:
                raise RadioBrowserError(
                    f"Internet-Radio.com HTTP {exc.code} for {urlparse(url).path}"
                ) from exc
            raise RadioBrowserError(
                f"Internet-Radio.com request failed with HTTP {exc.code}"
            ) from exc
        except (TimeoutError, URLError, OSError) as exc:
            raise RadioBrowserError(
                f"Internet-Radio.com request failed: {exc}"
            ) from exc
        if len(data) > MAX_HTML_BYTES:
            raise RadioBrowserError("Internet-Radio.com page was unexpectedly large")
        text = data.decode(content_type, errors="replace")
        with self._lock:
            self._last_request_at = time.monotonic()
            if len(self._page_cache)>=64:self._page_cache.pop(next(iter(self._page_cache)))
            self._page_cache[url] = (self._last_request_at, text)
        return text

    def _resolve_playlist(self, url: str, *, depth: int) -> str:
        if depth >= 3 or not _looks_like_playlist(url):
            return url
        request = Request(
            url,
            headers={
                "User-Agent": self.user_agent,
                "Accept": (
                    "audio/x-scpls,audio/x-mpegurl,application/vnd.apple.mpegurl,"
                    "audio/mpeg,*/*;q=0.5"
                ),
            },
        )
        try:
            response = self._open_playlist(request, url)
            with response:
                final_url = response.geturl()
                content_type = response.headers.get_content_type().casefold()
                if content_type.startswith("audio/") and content_type not in {
                    "audio/x-scpls",
                    "audio/x-mpegurl",
                    "audio/mpegurl",
                    "audio/vnd.apple.mpegurl",
                }:
                    # A listen.pls URL may redirect straight to an infinite live
                    # stream. Do not consume audio here merely to discover that.
                    return final_url
                data = response.read(MAX_PLAYLIST_BYTES + 1)
        except (HTTPError, TimeoutError, URLError, OSError) as exc:
            LOGGER.warning(
                "Internet-Radio.com playlist resolution failed for %s: %s; "
                "letting FFmpeg try the original URL",
                url,
                exc,
            )
            return url
        if len(data) > MAX_PLAYLIST_BYTES:
            LOGGER.warning("Playlist was unexpectedly large: %s", url)
            return url
        text = data.decode("utf-8-sig", errors="replace")
        next_url = _first_playlist_entry(text)
        if not next_url:
            return final_url
        next_url = urljoin(final_url, next_url)
        return self._resolve_playlist(next_url, depth=depth + 1)


    def _open_playlist(self, request: Request, url: str):
        return urlopen(request, timeout=self.timeout)

    def _remember_stations(self, stations: Iterable[RadioStation]) -> None:
        with self._lock:
            for station in stations:
                self._station_cache[station.stationuuid] = station


@dataclass(slots=True)
class _LinearItem:
    playlist_links: list[str]
    name: str = ""
    text_parts: list[str] = field(default_factory=list)
    homepage: str = ""

    @property
    def text(self) -> str:
        return _clean_text(" ".join(self.text_parts))


class _LinearParser(HTMLParser):
    def __init__(self, client: InternetRadioClient) -> None:
        super().__init__(convert_charrefs=True)
        self.client = client
        self.items: list[_LinearItem] = []
        self.pending_playlists: list[str] = []
        self.current: _LinearItem | None = None
        self._anchor_href = ""
        self._anchor_text: list[str] = []
        self._heading_depth = 0
        self._heading_text: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        tag = tag.lower()
        attrs_dict = {name.lower(): value or "" for name, value in attrs}
        if tag == "a":
            self._anchor_href = attrs_dict.get("href", "")
            self._anchor_text = []
        if tag in {"h2", "h3", "h4", "h5"}:
            self._heading_depth += 1
            self._heading_text = []

    def handle_endtag(self, tag: str) -> None:
        tag = tag.lower()
        if tag == "a":
            source = self.client._playlist_source(self._anchor_href)
            if source:
                if self.current is not None and self.current.name:
                    self.items.append(self.current)
                    self.current = None
                self.pending_playlists.append(self._anchor_href)
            elif self.current is not None and not self.current.homepage:
                absolute = urljoin(self.client.directory_root + "/", self._anchor_href)
                parsed = urlparse(absolute)
                if (
                    parsed.scheme in {"http", "https"}
                    and not parsed.netloc.casefold().endswith("internet-radio.com")
                ):
                    self.current.homepage = absolute
            self._anchor_href = ""
            self._anchor_text = []
        if tag in {"h2", "h3", "h4", "h5"} and self._heading_depth:
            self._heading_depth -= 1
            name = _clean_text(" ".join(self._heading_text))
            if self.pending_playlists and name:
                if self.current is not None and self.current.name:
                    self.items.append(self.current)
                self.current = _LinearItem(list(self.pending_playlists), name=name)
                self.pending_playlists.clear()
            self._heading_text = []

    def handle_data(self, data: str) -> None:
        if self._anchor_href:
            self._anchor_text.append(data)
        if self._heading_depth:
            self._heading_text.append(data)
        elif self.current is not None:
            self.current.text_parts.append(data)

    def close(self) -> None:
        super().close()
        if self.current is not None and self.current.name:
            self.items.append(self.current)
            self.current = None


def _clean_text(value: str) -> str:
    return " ".join(html_module.unescape(value).split())


def _extract_genres(value: str) -> str:
    match = re.search(
        r"\bGenres?\s*:\s*(.+?)(?=(?:\.pls|\.m3u|No Web Player|"
        r"Listeners?\s*:|Bitrate\s*:|\d[\d,]*\s+Listeners?\b|"
        r"\d[\d,]*\s+Kbps\b|$))",
        value,
        flags=re.IGNORECASE,
    )
    if not match:
        return ""
    return _clean_text(match.group(1)).strip(" ·|,")


_LISTENER_PATTERNS = (
    r"\b(\d[\d,]*)\s+listeners?\b",
    r"\blisteners?\s*[:\-]?\s*(\d[\d,]*)\b",
)
_BITRATE_PATTERNS = (
    r"\b(\d[\d,]*)\s*k(?:ilo)?bps\b",
    r"\bbitrate\s*[:\-]?\s*(\d[\d,]*)\b",
)


def _extract_station_metrics(block: _Node) -> tuple[int, int]:
    """Extract listeners and bitrate from labelled station-card widgets.

    The directory has used several layouts, including value-first cards,
    label-first station pages, and split label/value spans.  Parsing the whole
    flattened card can become ambiguous when both column labels precede both
    values.  Prefer the smallest DOM fragment that contains exactly one metric
    family, then use the full card only as an unambiguous fallback.
    """
    listeners = 0
    bitrate = 0
    fragments: list[tuple[int, str]] = []

    for node in block.iter_nodes():
        own = node.own_text()
        if own:
            fragments.append((0, own))
        text = node.text()
        if text and text != own and len(text) <= 160:
            fragments.append((1, text))

    # Shorter, directly-owned fragments are the strongest association.
    fragments.sort(key=lambda item: (item[0], len(item[1])))
    for _kind, fragment in fragments:
        lower = fragment.casefold()
        has_listener_label = "listener" in lower
        has_bitrate_label = "bitrate" in lower or "kbps" in lower

        # A fragment containing both metric families is a broad container, not
        # a reliable label/value widget.  Leave it for the guarded fallback.
        if has_listener_label and not has_bitrate_label and not listeners:
            listeners = _extract_number_variants(fragment, _LISTENER_PATTERNS)
        if has_bitrate_label and not has_listener_label and not bitrate:
            bitrate = _extract_number_variants(fragment, _BITRATE_PATTERNS)
        if listeners and bitrate:
            return listeners, bitrate

    fallback_listeners, fallback_bitrate = _extract_station_metrics_text(
        block.text()
    )
    return listeners or fallback_listeners, bitrate or fallback_bitrate


def _extract_station_metrics_text(value: str) -> tuple[int, int]:
    """Text-only metric fallback with unit-bearing forms preferred first."""
    listeners = _extract_number_variants(value, _LISTENER_PATTERNS)
    bitrate = _extract_number_variants(value, _BITRATE_PATTERNS)
    return listeners, bitrate


def _extract_listeners(value: str) -> int:
    # Retained for compatibility with callers and tests that parse a fragment.
    return _extract_station_metrics_text(value)[0]


def _extract_bitrate(value: str) -> int:
    # Retained for compatibility with callers and tests that parse a fragment.
    return _extract_station_metrics_text(value)[1]


def _extract_number_variants(value: str, patterns: Iterable[str]) -> int:
    for pattern in patterns:
        number = _extract_number(value, pattern)
        if number:
            return number
    return 0


def _extract_number(value: str, pattern: str) -> int:
    match = re.search(pattern, value, flags=re.IGNORECASE)
    if not match:
        return 0
    try:
        return int(match.group(1).replace(",", ""))
    except ValueError:
        return 0


def _is_certificate_verification_error(exc: BaseException) -> bool:
    current: BaseException | object = exc
    seen: set[int] = set()
    while isinstance(current, BaseException) and id(current) not in seen:
        seen.add(id(current))
        if isinstance(current, ssl.SSLCertVerificationError):
            return True
        text = str(current).casefold()
        if "certificate_verify_failed" in text or "certificate has expired" in text:
            return True
        reason = getattr(current, "reason", None)
        if isinstance(reason, BaseException):
            current = reason
            continue
        cause = current.__cause__ or current.__context__
        if isinstance(cause, BaseException):
            current = cause
            continue
        break
    return False


def _infer_codec(value: str, url: str) -> str:
    lower = f"{value} {url}".casefold()
    if "audio/aac" in lower or "aac+" in lower or ".aac" in lower:
        return "AAC"
    if "audio/ogg" in lower or ".ogg" in lower or "opus" in lower:
        return "OGG"
    if "audio/mpeg" in lower or ".mp3" in lower or "listen.pls" in lower:
        return "MP3"
    return ""


def _station_id(url: str) -> str:
    digest = hashlib.sha256(url.strip().encode("utf-8")).hexdigest()[:24]
    return f"internet-radio-{digest}"


def _looks_like_playlist(url: str) -> bool:
    parsed = urlparse(url)
    path = parsed.path.casefold()
    lower = url.casefold()
    return path.endswith((".pls", ".m3u", ".m3u8")) or "listen.pls" in lower


def _first_playlist_entry(text: str) -> str:
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        match = re.match(r"File\d+\s*=\s*(.+)", stripped, flags=re.IGNORECASE)
        if match:
            return match.group(1).strip()
    for line in text.splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith(("#", "[")) and "=" not in stripped:
            return stripped
    match = re.search(r"<location>\s*(.*?)\s*</location>", text, flags=re.I | re.S)
    return html_module.unescape(match.group(1).strip()) if match else ""
