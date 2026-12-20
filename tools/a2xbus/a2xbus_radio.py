#!/usr/bin/env python3
"""A2XBus radio A1: one explicitly authorized LAN PCM consumer.
Separate port from A1 ECHO. No remote URL selection or shell execution.
Linux/Pi/Debian only; ffmpeg handles compressed stream and resampling."""
import argparse
import ipaddress
import os
import select
import socket
import struct
import subprocess
import time
import threading
import zlib

HEADER = struct.Struct("!4sBBHIII")
FORMAT = struct.Struct("!IBBBB")
OPEN, PCM, RESPONSE = 0x10, 0x11, 1
BLOCK = 1024

def packet(op, seq, data=b"", flags=RESPONSE):
    return HEADER.pack(b"AXB1", 1, op, flags, seq, len(data),
                       zlib.crc32(data) & 0xffffffff) + data

def recv_exact(sock, count):
    result = bytearray()
    while len(result) < count:
        part = sock.recv(count - len(result))
        if not part:
            raise EOFError("client closed")
        result.extend(part)
    return bytes(result)

def read_pcm(pipe):
    data = bytearray()
    deadline = time.monotonic() + 8
    while len(data) < BLOCK:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([pipe], [], [], remaining)[0]:
            raise TimeoutError("decoder produced no complete PCM block")
        part = os.read(pipe.fileno(), BLOCK - len(data))
        if not part:
            raise EOFError("decoder ended")
        data.extend(part)
    return bytes(data)

def command(args):
    metadata=getattr(args,"metadata",None)
    base = ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "verbose" if metadata else "warning", "-nostats"]
    if args.tone:
        base += ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100",
                 "-af", "volume=0.2"]
    else:
        if getattr(args,"live",False):base += ["-protocol_whitelist","http,https,tcp,tls,crypto"]
        if metadata:base += ["-icy","1"]
        base += ["-rw_timeout", "5000000", "-i", args.url,
                 "-af", f"volume={args.gain:.6f}"]
    return base + ["-vn", "-sn", "-dn", "-ac", "2", "-ar", "44100",
                   "-c:a", "pcm_s16le", "-f", "s16le", "pipe:1"]

def icy_title(line):
    # FFmpeg 6.x/7.x HTTP verbose log; consume only actual StreamTitle updates.
    text=line.decode("utf-8","replace") if isinstance(line,bytes) else line
    marker="Metadata update for StreamTitle: "
    if marker not in text:return None
    raw=text.split(marker,1)[1].strip()
    return "".join(c if c.isprintable() else " " for c in raw)[:180]

def drain_metadata(pipe,callback):
    try:
        while True:
            line=pipe.readline(8192)
            if not line:break
            title=icy_title(line)
            if title is not None:callback(title)
    except (OSError,ValueError):pass

class DeliveryTiming:
    """Decoder/relay read, socket send and send-completion gap (not wire arrival).
    Bounded counters, no per-block log under normal playback."""
    def __init__(self,peer,kind,clock=time.monotonic_ns,emit=None):
        self.peer,self.kind,self.clock=peer,kind,clock
        self.emit=emit or (lambda line:print(line,flush=True))
        self.start=clock();self.prev=None;self.last_event=None
        self.blocks=self.late=self.max_read=self.max_send=self.max_gap=0
    def record(self,seq,read_ns,send_ns,end=None):
        end=self.clock() if end is None else end
        gap=0 if self.prev is None else end-self.prev
        self.prev=end;self.blocks+=1
        self.max_read=max(self.max_read,read_ns)
        self.max_send=max(self.max_send,send_ns)
        self.max_gap=max(self.max_gap,gap)
        if gap>=35_000_000:
            self.late+=1
            if self.last_event is None or end-self.last_event>=2_000_000_000:
                self.last_event=end
                self.emit(f"AXGW GAP {self.peer} {self.kind} SEQ={seq} GAP={gap//1000} READ={read_ns//1000} SEND={send_ns//1000} us")
        if end-self.start>=30_000_000_000:
            self.report(end)
    def report(self,end=None):
        if not self.blocks:return
        end=self.clock() if end is None else end
        self.emit(f"AXGW {self.peer} {self.kind} BLK={self.blocks} G35={self.late} GAPMAX={self.max_gap//1000} READMAX={self.max_read//1000} SENDMAX={self.max_send//1000} us")
        self.start=end
        self.blocks=self.late=self.max_read=self.max_send=self.max_gap=0

def serve_client(conn, peer, args, on_open=None):
    conn.settimeout(5)
    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    conn.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 16384)
    if recv_exact(conn, HEADER.size) != packet(OPEN, 1, flags=0):
        raise ValueError("invalid RADIO_OPEN")
    if getattr(args,'live',False):args.url=args.resolve()
    callback=getattr(args,"metadata",None)
    proc = subprocess.Popen(command(args), stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE if callback else None,
                            stdin=subprocess.DEVNULL, bufsize=0)
    reader=None
    if callback:
        reader=threading.Thread(target=drain_metadata,args=(proc.stderr,callback),daemon=True);reader.start()
    def decoder_block():
        try:
            return read_pcm(proc.stdout)
        except (OSError,EOFError) as exc:
            print(f"AXR DECODER {peer} RC={proc.poll()} REASON={exc}",flush=True)
            raise
    count = 0
    timing=DeliveryTiming(peer,"radio") if getattr(args,"timing",False) else None
    try:
        # Decode the first block before advertising success.
        t=time.monotonic_ns() if timing else 0
        data = decoder_block()
        read_ns=time.monotonic_ns()-t if timing else 0
        conn.sendall(packet(OPEN, 1, FORMAT.pack(44100, 2, 16, 1, 0)))
        print(f"AXR OPEN {peer} 44100 S16LE stereo", flush=True)
        if on_open: on_open()
        seq = 2
        while True:
            t=time.monotonic_ns() if timing else 0
            conn.sendall(packet(PCM, seq, data))
            if timing:
                end=time.monotonic_ns();timing.record(seq,read_ns,end-t,end)
            count += 1
            seq = (seq + 1) & 0xffffffff
            t=time.monotonic_ns() if timing else 0
            data = decoder_block()
            read_ns=time.monotonic_ns()-t if timing else 0
    finally:
        # Close reader first: a blocked ffmpeg pipe writer can then exit.
        proc.stdout.close()
        proc.terminate()
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        if reader:
            reader.join(timeout=2)
            proc.stderr.close()
        if timing:timing.report()
        print(f"AXR CLOSE {peer} blocks={count}", flush=True)

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--bind", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=48722)
    ap.add_argument("--allow", required=True, action="append",
                    help="permitted client IPv4; repeat for multiple addresses")
    source = ap.add_mutually_exclusive_group(required=True)
    source.add_argument("--tone", action="store_true")
    source.add_argument("--url", help="operator-selected HTTP(S) radio stream")
    ap.add_argument("--gain", type=float, default=0.5,
                    help="radio volume multiplier 0..1; default 0.5")
    args = ap.parse_args()
    if not 0 <= args.gain <= 1:
        ap.error("--gain must be between 0 and 1")
    allowed = {str(ipaddress.IPv4Address(ip)) for ip in args.allow}
    if args.url and not args.url.lower().startswith(("http://", "https://")):
        ap.error("use an HTTP(S) stream URL")
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((args.bind, args.port))
        listener.listen(1)
        print(f"AXR A1 {args.bind}:{args.port}; allow={sorted(allowed)}", flush=True)
        while True:
            conn, (peer, _) = listener.accept()
            with conn:
                if peer not in allowed:
                    print(f"AXR DENY {peer}", flush=True)
                    continue
                try:
                    serve_client(conn, peer, args)
                except (OSError, EOFError, ValueError) as exc:
                    print(f"AXR END {peer}: {exc}", flush=True)

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
