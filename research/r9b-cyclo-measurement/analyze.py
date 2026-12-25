#!/usr/bin/env python3
"""Summarize GSplus CPU events and separately logged renderer decisions."""
import collections
import csv
import sys
from pathlib import Path

root = Path(sys.argv[1])
T = 65536
frame_ticks = 65 * 262 * T
writes = []
palette = []
scb = []
for r in csv.DictReader((root / 'raster.csv').open()):
    address = int(r['address'], 16)
    t = int(r['tick'])
    v = int(r['vbl_tick'])
    if r['op'] == 'W' and address & 0xffff == 0xc034 and r['pc'] == '000a1e':
        writes.append((t, v, int(r['value'], 16) & 15))
    if r['op'] == 'P':
        if 0x9d00 <= (address & 0xffff) < 0x9e00:
            scb.append((t, address, int(r['value'], 16)))
        elif 0x9e00 <= (address & 0xffff) < 0xa000:
            palette.append((t, address, int(r['value'], 16)))

import bisect
pt = [t for t, _, _ in palette]
lag = collections.defaultdict(collections.Counter)
for t, _, _ in writes:
    for address in (0xe19e00, 0xe19e01):
        i = bisect.bisect_right(pt, t)
        while i < len(palette) and palette[i][0] <= t + 20 * T:
            if palette[i][1] == address:
                lag[hex(address)][(palette[i][0] - t) / T] += 1
                break
            i += 1

by_frame = collections.defaultdict(list)
for t, v, c in writes:
    by_frame[v].append((t, c))
intervals = collections.Counter((b[0]-a[0])/T for w in by_frame.values()
                                for a,b in zip(w,w[1:]))
phase = collections.Counter(int((t-v)//T) % 65 for t,v,c in writes)
snapshots = collections.Counter()
for r in csv.DictReader((root / 'palette_snapshots.csv').open()):
    snapshots[int(r['scb'],16)] += 1
segments = list(csv.DictReader((root / 'border_segments.csv').open()))
print('C034 writes at $00:A1E', len(writes), 'frames', len(by_frame))
print('Most common intra-frame intervals', intervals.most_common(5))
print('Horizontal phase bins (integer native cycles)', sorted(phase.items()))
print('SCB shadow writes', len(scb), 'palette shadow writes', len(palette))
for addr, hist in sorted(lag.items()):
    print('Next palette write within 20 cycles', addr, hist.most_common(5))
print('Renderer SCB snapshots', [(hex(k),v) for k,v in snapshots.most_common()])
print('Renderer segment records', len(segments))
# Renderer usually processes the preceding frame's border changes.
# Match only records whose integer timestamp and color agree.
by_integer = {(v, (t-v)//T, c) for t,v,c in writes}
matched = 0
examples = []
for r in segments:
    previous_vbl = int(r['render_vbl']) - frame_ticks
    color = int(r.get('next_color', r.get(' next_color', '0')))
    cycle = int(r['integer_cycle'])
    if (previous_vbl, cycle, color) in by_integer:
        matched += 1
        if len(examples) < 8:
            examples.append((cycle//65, round(cycle%65,3), int(r['viewport_row'] if 'viewport_row' in r else r['renderer_line']), int(r['offset']), color))
print('Renderer segments matched to preceding-frame C034 integer timestamp and color', matched)
print('Examples (CPU line, integer h, renderer line, renderer offset, color)', examples)
print('Renderer snapshots are batched redraw observations, not physical VGC fetch timestamps.')
