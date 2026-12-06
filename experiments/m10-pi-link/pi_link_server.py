#!/usr/bin/env python3
"""A2FPGA M10 A1 bounded single-client TCP bench. No filesystem or shell RPC."""
import argparse
import socket
import struct
import time

HEADER = struct.Struct("<4sB3xI")
MAGIC = b"A2P1"
MAX_BYTES = 1024 * 1024
CHUNK = 1024
DEADLINE = 35.0

def pattern(offset, n):
    return bytes(((i * 31) ^ (i >> 8) ^ (i >> 16)) & 255
                 for i in range(offset, offset + n))

def exact(sock, n, deadline):
    out = bytearray()
    while len(out) < n:
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError("request deadline")
        sock.settimeout(min(left, 5))
        part = sock.recv(n - len(out))
        if not part:
            raise EOFError
        out.extend(part)
    return bytes(out)

def send(sock, data, deadline):
    left = deadline - time.monotonic()
    if left <= 0:
        raise TimeoutError("request deadline")
    sock.settimeout(min(left, 5))
    sock.sendall(data)

def session(sock):
    # A full MCU test sends 16 echos, one download and one upload.
    # Cap requests to prevent an indefinitely retained worker.
    for _ in range(32):
        deadline = time.monotonic() + DEADLINE
        raw = exact(sock, HEADER.size, deadline)
        magic, op, n = HEADER.unpack(raw)
        if magic != MAGIC or raw[5:8] != b"\0\0\0" or not 0 < n <= MAX_BYTES:
            raise ValueError("invalid header")
        start = time.monotonic()
        reply = HEADER.pack(MAGIC, op | 0x80, n)
        if op == 1:
            if n > CHUNK:
                raise ValueError("echo too large")
            data = exact(sock, n, deadline)
            send(sock, reply + data, deadline)
        elif op == 2:
            send(sock, reply, deadline)
            for off in range(0, n, CHUNK):
                send(sock, pattern(off, min(CHUNK, n - off)), deadline)
        elif op == 3:
            for off in range(0, n, CHUNK):
                count = min(CHUNK, n - off)
                if exact(sock, count, deadline) != pattern(off, count):
                    raise ValueError(f"upload mismatch at {off}")
            send(sock, reply, deadline)
        else:
            raise ValueError("unknown operation")
        if op != 1:
            elapsed = max(time.monotonic() - start, 1e-6)
            detail = "verified upload" if op == 3 else "download sent; MCU checks bytes"
            print(f"op={op} bytes={n} {n/elapsed/1024:.1f} KiB/s {detail}", flush=True)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bind", default="192.168.77.1")
    ap.add_argument("--port", type=int, default=19777)
    args = ap.parse_args()
    with socket.socket() as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((args.bind, args.port))
        listener.listen(1)
        print(f"M10 A1 listening on {args.bind}:{args.port}", flush=True)
        while True:
            conn, addr = listener.accept()
            print("client", addr, flush=True)
            with conn:
                conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                try:
                    session(conn)
                except EOFError:
                    pass
                except (OSError, ValueError) as exc:
                    print("session ended:", exc, flush=True)

if __name__ == "__main__":
    main()
