#!/usr/bin/env python3
"""M11-A2 first transport milestone: operator-selected register replay over AXB PCM.
Run from tools/a2xbus. No remote file selection or register injection.
"""
import argparse
import ipaddress
import socket
import subprocess
import tempfile
import time
from pathlib import Path
from audio.render import render
from a2xbus_radio import REPLAY_PORT, HEADER, FORMAT, OPEN, PCM, BLOCK, packet, recv_exact

RATE = 44100

def stream(conn, pcm):
    conn.settimeout(5)
    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    conn.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 16384)
    if recv_exact(conn, HEADER.size) != packet(OPEN, 1, flags=0):
        raise ValueError("invalid PCM OPEN")
    conn.sendall(packet(OPEN, 1, FORMAT.pack(RATE, 2, 16, 1, 0)))
    seq = 2
    deadline = time.monotonic()
    with open(pcm, "rb") as src:
        while True:
            data = src.read(BLOCK)
            if not data:
                src.seek(0)
                data = src.read(BLOCK)
            if not data:
                raise ValueError("empty PCM")
            conn.sendall(packet(PCM, seq, data.ljust(BLOCK, b"\0")))
            seq = (seq + 1) & 0xffffffff
            deadline += BLOCK / (RATE * 4)
            now = time.monotonic()
            if deadline < now:
                deadline = now
            time.sleep(max(0, deadline - now))

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path)
    p.add_argument("--chips", type=int, choices=(2,4), default=2)
    p.add_argument("--bind", default="127.0.0.1")
    p.add_argument("--port", type=int, default=REPLAY_PORT)
    p.add_argument("--allow", action="append", required=True)
    a = p.parse_args()
    allowed = {str(ipaddress.IPv4Address(x)) for x in a.allow}
    with tempfile.TemporaryDirectory() as tmp:
        wav = Path(tmp)/"render.wav"
        pcm = Path(tmp)/"render.pcm"
        render(a.source.read_bytes(), wav, a.chips)
        subprocess.run(["ffmpeg","-nostdin","-v","error","-i",str(wav),
                        "-ar",str(RATE),"-ac","2","-f","s16le",str(pcm)],check=True)
        if not pcm.stat().st_size:
            raise ValueError("empty PCM")
        with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as listener:
            listener.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1)
            listener.bind((a.bind,a.port))
            listener.listen(1)
            print(f"M11-A2 replay PCM {a.bind}:{a.port}",flush=True)
            while True:
                conn,(peer,_) = listener.accept()
                with conn:
                    if peer not in allowed:
                        continue
                    try:
                        stream(conn,pcm)
                    except (OSError,EOFError,ValueError) as exc:
                        print(f"PCM close {peer}: {exc}",flush=True)

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
