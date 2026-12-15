#!/usr/bin/env python3
"""A2XBus Radio A1.1: gateway-owned catalog and per-endpoint selection.
Only the operator's trusted JSON catalog supplies decoder URLs.
Control port 48723 is separate from unchanged AXB PCM port 48722.
Selection applies at the next PCM OPEN, never silently interrupts audio.
"""
import argparse
import ipaddress
import json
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

CAPS, SEARCH, SELECT, STATUS = 0x20, 0x21, 0x22, 0x23
DESCRIBE, SEARCH_SMALL = 0x24, 0x25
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
        out[sid] = dict(id=sid, name=name, genre=genre, url=url, bitrate=rate)
    return out

class State:
    def __init__(self, catalog, default, gain, name, pcm_port=48722, control_port=48723):
        if default not in catalog:
            raise ValueError("default ID not present in catalog")
        self.catalog, self.default, self.gain = catalog, default, gain
        self.name = name
        self.pcm_port, self.control_port = pcm_port, control_port
        self.lock = threading.Lock()
        self.selected, self.active = {}, {}

    def control(self, peer, op, data):
        if op == CAPS and not data:
            # protocol major/minor, page size, capability bits, printable gateway name
            return bytes((1, 1, PAGE, 7)) + display(self.name, 32)
        if op == DESCRIBE and not data:
            return RESOURCE.pack(1, 1, 7, SMALL_PAGE, self.pcm_port, self.control_port, display(self.name, 32))
        if op in (SEARCH, SEARCH_SMALL) and 2 <= len(data) <= 66:
            offset = int.from_bytes(data[:2], "big")
            query = data[2:].decode("ascii").strip().casefold()
            matches = [s for s in self.catalog.values()
                       if query in (s["name"] + " " + s["genre"]).casefold()]
            size = PAGE if op == SEARCH else SMALL_PAGE
            page = matches[offset:offset + size]
            return SEARCH_HEADER.pack(offset, len(matches), len(page)) + b"".join(
                RECORD.pack(s["id"], s["bitrate"], display(s["name"], 40),
                            display(s["genre"], 20)) for s in page)
        if op == SELECT and len(data) == 4:
            sid = int.from_bytes(data, "big")
            if sid not in self.catalog:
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
            except (ValueError, UnicodeError) as exc:
                response = str(exc).encode("ascii", "replace")[:80]
                flags = RESPONSE | ERROR
            self.request.sendall(pcm.packet(op, seq, response, flags))
        except (OSError, ValueError, EOFError):
            return

class DiscoveryHandler(socketserver.BaseRequestHandler):
    def handle(self):
        data, sock = self.request
        if self.client_address[0] not in self.server.allowed or len(data) != pcm.HEADER.size:
            return
        magic, ver, op, flags, seq, n, crc = pcm.HEADER.unpack(data)
        if (magic, ver, op, flags, n, crc) != (b'AXB1', 1, DESCRIBE, 0, 0, 0):
            return
        sock.sendto(pcm.packet(op, seq, self.server.state.control(self.client_address[0], op, b''), RESPONSE), self.client_address)

class DiscoveryServer(socketserver.UDPServer):
    allow_reuse_address = True

class ControlServer(socketserver.TCPServer):
    allow_reuse_address = True
    request_queue_size = 4

def serve_pcm(listener, state, allowed):
    while True:
        conn, (peer, _) = listener.accept()
        with conn:
            if peer not in allowed:
                continue
            with state.lock:
                sid = state.selected.get(peer, state.default)
                state.active[peer] = sid  # reserved/connecting or streaming
            args = SimpleNamespace(tone=False, url=state.catalog[sid]["url"],
                                   gain=state.gain)
            print(f"AXR SELECT {peer} ID={sid} {state.catalog[sid]['name']}", flush=True)
            try:
                pcm.serve_client(conn, peer, args)
            except (OSError, EOFError, ValueError) as exc:
                print(f"AXR END {peer}: {exc}", flush=True)
            finally:
                with state.lock:
                    state.active.pop(peer, None)

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--allow", action="append", required=True)
    p.add_argument("--catalog", required=True)
    p.add_argument("--default", type=int, required=True)
    p.add_argument("--gain", type=float, default=0.8)
    p.add_argument("--name", default="A2XBUS-01")
    p.add_argument("--port", type=int, default=48722)
    p.add_argument("--control-port", type=int, default=48723)
    p.add_argument("--discovery-bind", help="UDP bind (0.0.0.0 enables LAN broadcast); defaults to --bind")
    a = p.parse_args()
    if not 0 <= a.gain <= 1 or a.port == a.control_port:
        p.error("gain must be 0..1 and ports must differ")
    allowed = {str(ipaddress.IPv4Address(ip)) for ip in a.allow}
    state = State(load_catalog(a.catalog), a.default, a.gain, a.name, a.port, a.control_port)
    with ControlServer((a.bind, a.control_port), ControlHandler) as control, DiscoveryServer((a.discovery_bind or a.bind, a.control_port), DiscoveryHandler) as discovery:
        control.allowed, control.state = allowed, state
        discovery.allowed, discovery.state = allowed, state
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind((a.bind, a.port))
            listener.listen(1)
            worker = threading.Thread(target=control.serve_forever, daemon=True)
            worker.start()
            dw = threading.Thread(target=discovery.serve_forever, daemon=True)
            dw.start()
            print(f"AXR A1.1 PCM={a.port} CONTROL={a.control_port} STATIONS={len(state.catalog)}", flush=True)
            try:
                serve_pcm(listener, state, allowed)
            finally:
                control.shutdown()
                discovery.shutdown()
                worker.join()
                dw.join()

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
