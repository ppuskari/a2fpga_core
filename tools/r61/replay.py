"""Replay captured NEWVIDEO / color writes against the Enhanced mixed path."""
import argparse
import csv
import re
import shutil
import struct
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
VIDEO = ROOT / 'hdl/video'


def between(s, a, b):
    i = s.index(a)
    return s[i:s.index(b, i)]


def flat(name):
    s = (VIDEO / (name+'.sv')).read_text()
    # Icarus 12 has no interface modport support.
    for p in ('fb_read_port', 'fb_write_port'):
        ports = ('input wire ready', 'input wire available', 'input wire [31:0] q',
                 'output wire [20:0] addr', 'output wire [31:0] data',
                 'output wire [3:0] byte_en', 'output wire rd', 'output wire wr',
                 'output wire burst')
        spec = ',\n'.join(f'{t} {p}_{k}' for t, k in (v.rsplit(' ',1) for v in ports))+','
        s = re.sub(r'mem_port_if.client\s+'+p+',', spec, s).replace(p+'.',p+'_')
    if name == 'sdram_framebuffer':
        return s
    producer = name != 'framebuffer_writer'
    timing, rgb = ('input','output') if producer else ('output','input')
    ps = (f'{timing} wire [8:0] scanline, {timing} wire hsync, vsync, pixel_clk_en, '
          f'{rgb} wire active, {rgb} wire [7:0] r,g,b,')
    s = re.sub(r'pixel_stream_if\.\w+ pixel_stream,',ps,s).replace('pixel_stream.', '')
    s = s.replace('a2mem_if.slave a2mem_if,','input wire [7:0] colors, input wire shr,')
    s = s.replace('video_control_if.display video_control_if,','')
    s = re.sub(r'video_control_if\.\w+\((a2mem_if\.\w+)\)',r'\1',s)
    modes = dict(GS_LANGUAGE="3'd0", TEXT_MODE="1'b1", COL80="1'b1", STORE80="1'b1",
                 TEXT_COLOR='colors[7:4]',BACKGROUND_COLOR='colors[3:0]', SHRG_MODE='shr')
    s = re.sub(r'a2mem_if\.(\w+)',lambda m:modes.get(m[1],"1'b0"),s)
    s = s.replace('video_control_if.enable',"1'b0")
    # Expand constant array initializers for Icarus.
    def init(m):
        values = m[3].split(',')
        return m[1]+';\ninitial begin\n'+'\n'.join(
            f'    {m[2]}[{i}]={v.strip()};' for i,v in enumerate(values))+'\nend'
    return re.sub(r"(reg \[.*?\] (\w+)\[0:\d+\]) = '\{([^}]+)\}[^;]*;",init,s)


def snapshot(d, raw):
    """Convert linear E1 data and independently decode all 72 visible SHR rows."""
    words = struct.unpack('<8192I', raw)
    (d/'aux.hex').write_text(''.join(f'{v:08x}\n' for v in words))
    out = []
    for row in range(60,132):
        scb = raw[32000+row]
        assert scb in (0,0x81), 'expected 320 or 640 without fill'
        pal = struct.unpack_from('<16H',raw,32256+32*(scb&15))
        def rgb(i):
            c = pal[i]
            return ((c&0xf00)<<4) | ((c&0xf0)<<3) | ((c&15)<<1)
        for byte in raw[row*160:(row+1)*160]:
            if scb&128:
                dots = [rgb(base+((byte>>shift)&3))
                        for base,shift in [(8,6),(12,4),(0,2),(4,0)]]
            else:
                dots = [rgb(byte>>4)]*2 + [rgb(byte&15)]*2
            out.extend([dots[0] | dots[1]<<16, dots[2] | dots[3]<<16])
    assert len(out)==72*320
    (d/'pixels.hex').write_text(''.join(f'{v:08x}\n' for v in out))


def replay(d, image, stress):
    line_ticks = 3432 if stress else 3441
    latency = 42 if stress else 18
    if image:
        snapshot(d,image.read_bytes())
    board = (ROOT/'boards/a2n20v2-Enhanced/hdl/top.sv').read_text()
    control = between(board,'    // VDP raster counter','    apple_video_gen #(')
    control += between(board,'    wire narrow_shr','    // SDRAM framebuffer:')
    for key, value in {'a2bus_if.sw_gs':'gs','video_control_if.enable':'console',
                       'a2mem_if.TEXT_MODE':'txt','a2mem_if.SHRG_MODE':'shr'}.items():
        control = control.replace(key,value)
    (d/'control.svh').write_text(control)
    for module in ('vgc_gen','apple_video_gen','framebuffer_writer','sdram_framebuffer'):
        (d/(module+'.sv')).write_text(flat(module))
    shutil.copy(VIDEO/'gs_text.hex',d)
    with (HERE/'tlp.csv').open() as f:
        events = [r for r in csv.DictReader(f) if r['pass']=='2']
    assert len(events)==236
    changes = {}
    for r in events:
        line = int(r['line'])
        signal = {'E0C029':'shr', 'E0C034':'border', 'E0C022':'colors'}.get(r['address'])
        if signal:
            val = int(r['new'],16)
            if signal=='shr':
                val >>= 7
            changes.setdefault(line,[]).append((round(int(r['h65'])*3432/65) if stress else int(r['h65'])*53, signal, val))
    lines = []
    for n in [*range(238,262),*range(238)]:
        lines.append(f'line_start({n});')
        last=0
        for t,k,v in changes.get(n,[]):
            lines.append(f'repeat({t-last}) @(negedge clk); {k}={v};')
            last=t
        lines.append(f'expected[{n}]=border; repeat({line_ticks-2-last}) @(negedge clk);')
    (d/'events.svh').write_text('\n'.join(lines))
    run(['iverilog','-g2012','-I',ROOT/'hdl','-s','mixed_tb','-o','mix',
         f'-Pmixed_tb.LATENCY={latency}',f'-Pmixed_tb.LINE_TICKS={line_ticks}',
         *sorted(d.glob('*.sv')), VIDEO/'gs_text_rom.sv', VIDEO/'gs_border_history.sv', HERE/'mixed_tb.sv'],cwd=d,check=True)
    run(['vvp','mix']+(['+snapshot'] if image else []),cwd=d,check=True)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('image',type=Path,nargs='?',help='32 KiB KEGS SHR snapshot')
    parser.add_argument('--stress',action='store_true',help='3432 clocks per line, 42-cycle reads')
    args = parser.parse_args()
    with TemporaryDirectory() as tmp:
        replay(Path(tmp),args.image,args.stress)
