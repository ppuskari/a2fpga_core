#!/usr/bin/env python3
"""A1.1 control probe: --source binds the endpoint identity (LAN IPv4)."""
import argparse
import socket
import struct
import zlib
import a2xbus_radio as pcm
import a2xbus_radio_gateway as gw

def rpc(host, port, source, op, data=b""):
    with socket.create_connection((host, port), timeout=4,
                                  source_address=(source, 0) if source else None) as s:
        s.sendall(pcm.packet(op, 1, data, flags=0))
        magic, ver, rop, flags, seq, n, crc = pcm.HEADER.unpack(
            pcm.recv_exact(s, pcm.HEADER.size))
        if (magic, ver, rop, seq) != (b"AXB1", 1, op, 1) or n > 1024 or flags not in (1, 3):
            raise ValueError("invalid response header")
        body = pcm.recv_exact(s, n)
        if zlib.crc32(body) & 0xffffffff != crc:
            raise ValueError("invalid response CRC")
        if flags & gw.ERROR:
            raise ValueError(body.decode("ascii", "replace"))
        return body

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("host")
    p.add_argument("--port", type=int, default=48723)
    p.add_argument("--source")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("caps")
    sub.add_parser("status")
    q = sub.add_parser("search")
    q.add_argument("query", nargs="?", default="")
    q.add_argument("--offset", type=int, default=0)
    q = sub.add_parser("select")
    q.add_argument("id", type=int)
    a = p.parse_args()
    def call(op, data=b""):
        return rpc(a.host, a.port, a.source, op, data)
    if a.cmd == "caps":
        b = call(gw.CAPS)
        print(f"{b[4:].decode().strip()} protocol={b[0]}.{b[1]} page={b[2]} caps={b[3]:02x}")
    elif a.cmd == "status":
        selected, active = struct.unpack("!II", call(gw.STATUS))
        print(f"selected={selected} active_or_opening={active}")
    elif a.cmd == "select":
        print("selected for next PCM OPEN:", struct.unpack("!I", call(gw.SELECT, struct.pack("!I", a.id)))[0])
    else:
        b = call(gw.SEARCH, struct.pack("!H", a.offset) + a.query.encode("ascii"))
        offset, total, count = gw.SEARCH_HEADER.unpack_from(b)
        if len(b) != gw.SEARCH_HEADER.size + count * gw.RECORD.size:
            raise ValueError("bad search response length")
        print(f"offset={offset} total={total} count={count}")
        for i in range(count):
            sid, rate, name, genre = gw.RECORD.unpack_from(b, gw.SEARCH_HEADER.size + i * gw.RECORD.size)
            print(f"{sid:10d} {name.decode().strip():40s} {genre.decode().strip():20s} {rate}k")

if __name__ == "__main__":
    main()
