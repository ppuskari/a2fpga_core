#!/usr/bin/env python3
"""Linux loopback smoke test for the real FFmpeg tone gateway."""
import socket
import struct
import subprocess
import sys
import time
import zlib
from pathlib import Path
from a2xbus_radio import HEADER, FORMAT, packet, recv_exact, OPEN, PCM

def main():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    srv = subprocess.Popen([sys.executable, str(Path(__file__).with_name("a2xbus_radio.py")),
                            "--bind", "127.0.0.1", "--port", str(port),
                            "--allow", "127.0.0.1", "--tone"],
                           stdout=subprocess.DEVNULL)
    def connect():
        for _ in range(100):
            try:
                return socket.create_connection(("127.0.0.1", port), 10)
            except OSError:
                if srv.poll() is not None:
                    raise RuntimeError("gateway exited")
                time.sleep(0.05)
        raise RuntimeError("gateway did not listen")
    def read_frame(sock, op, seq, size):
        h = HEADER.unpack(recv_exact(sock, HEADER.size))
        assert h[:6] == (b"AXB1", 1, op, 1, seq, size), h
        data = recv_exact(sock, size)
        assert zlib.crc32(data) & 0xffffffff == h[6]
        return data
    try:
        for run in range(2):
            with connect() as sock:
                msg = packet(OPEN, 1, flags=0)
                sock.sendall(msg[:3])
                time.sleep(0.02)
                sock.sendall(msg[3:])
                assert FORMAT.unpack(read_frame(sock, OPEN, 1, 8)) == (44100, 2, 16, 1, 0)
                data = b"".join(read_frame(sock, PCM, i, 1024) for i in range(2, 1002))
                samples = struct.unpack("<" + str(len(data)//2) + "h", data)
                left, right = samples[::2], samples[1::2]
                assert left == right
                assert 0 < max(left) < 8192
                crossings = sum(a <= 0 < b for a, b in zip(left, left[1:]))
                hz = crossings * 44100 / len(left)
                assert 438 < hz < 442, hz
                print(f"PASS run {run+1}: 1000 blocks, {len(data)} bytes, tone {hz:.2f} Hz")
            time.sleep(0.15)
        with connect() as sock:
            sock.sendall(packet(OPEN, 2, flags=0))
            assert sock.recv(1) == b""
            print("PASS invalid open rejected")
    finally:
        if srv.poll() is None:
            srv.send_signal(2)
            try:
                srv.wait(timeout=4)
            except subprocess.TimeoutExpired:
                srv.kill()
                srv.wait()

if __name__ == "__main__":
    main()
