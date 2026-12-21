#!/usr/bin/env python3
"""P1 explicit A6 PCM relay; one output publisher per IPv4 address."""
import argparse
from contextlib import closing
import ipaddress
import math
import socket
import struct
import threading
import time


def process(block, gain_db=0.0):
    """S16LE stereo, saturating gain, bit-exact unity, integer peak meters."""
    if not block or len(block) % 4:
        raise ValueError('invalid stereo PCM block')
    if not math.isfinite(gain_db) or not -96 <= gain_db <= 24:
        raise ValueError('gain must be between -96 and +24 dB')
    samples = struct.unpack('<' + 'h' * (len(block)//2), block)
    peak_in = max(map(abs, samples))
    if gain_db == 0:
        return block, peak_in, peak_in
    factor = 10 ** (gain_db / 20)
    out = [max(-32768, min(32767, round(s * factor))) for s in samples]
    return struct.pack('<' + 'h' * len(out), *out), peak_in, max(map(abs, out))


def relay(host, source, port, bind, gain_db, stop):
    import a2xbus_publish as pub
    import a2xbus_radio as pcm
    from a2xbus_capture import FORMAT, SOURCE_PCM
    source = str(ipaddress.IPv4Address(source))
    process(b'\0'*4, gain_db)
    with socket.create_connection((host, port), timeout=5, source_address=(bind, 0)) as output:
        local = output.getsockname()[0]
        if local == source:
            raise ValueError('input and output publisher IP must differ')
        output.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        # Acquire the upstream before advertising the output.
        with closing(pub.subscribe_blocks(host, source, stop, port)) as blocks:
            first = next(blocks, None)
            if first is None or stop.is_set():
                return
            if pub.request(output, pub.PUBLISH, FORMAT) != FORMAT:
                raise ValueError('invalid publish format acknowledgement')
            print(f'AudioFX {source} -> {local} gain={gain_db:g} dB', flush=True)
            from itertools import chain
            seq, count, pin, pout = 2, 0, 0, 0
            deadline = time.monotonic() + 1
            for block in chain((first,), blocks):
                if stop.is_set():
                    break
                if len(block) != pcm.BLOCK:
                    raise ValueError('unexpected PCM block size')
                data, a, b = process(block, gain_db)
                output.sendall(pcm.packet(SOURCE_PCM, seq, data, flags=0))
                seq = (seq + 1) & 0xffffffff
                count += 1
                pin, pout = max(pin, a), max(pout, b)
                if time.monotonic() >= deadline:
                    print(f'blocks={count} peak_in={pin} peak_out={pout}', flush=True)
                    pin = pout = 0
                    deadline = time.monotonic() + 1


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--host', required=True)
    p.add_argument('--source', required=True)
    p.add_argument('--port', type=int, default=48725)
    p.add_argument('--bind', default='0.0.0.0', help='local output publisher IPv4')
    p.add_argument('--gain-db', type=float, default=0)
    a = p.parse_args()
    try:
        relay(a.host, a.source, a.port, a.bind, a.gain_db, threading.Event())
    except KeyboardInterrupt:
        pass
    except (OSError, EOFError, ValueError) as exc:
        p.exit(1, f'AudioFX stopped: {exc}\n')


if __name__ == '__main__':
    main()
