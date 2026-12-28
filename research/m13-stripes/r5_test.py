"""R5 regression. Python 3 and Icarus 12. All temporary files outside the tree."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory
import re
import sys
import shutil

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
VIDEO = ROOT / 'hdl/video'
sys.path.insert(0, str(ROOT / 'tools'))
import gs_text_rom as font


def simulate(d, top, files, *options):
    run(['iverilog', '-g2012', '-I', ROOT / 'hdl', '-s', top, '-o', 'run.vvp',
         *options, *files], cwd=d, check=True)
    run(['vvp', 'run.vvp'], cwd=d, check=True)


def characters(d):
    run([sys.executable, ROOT/'tools/gs_text_rom.py', '--check'], check=True)
    shutil.copy(VIDEO/'gs_text.hex', d)
    base = bytes.fromhex((VIDEO/'video.hex').read_text())
    # Independent addressing oracle using original monitor character ranges.
    rows = []
    for gs in range(2):
        for language in range(8):
            replace = dict(zip(font.KEYS, font.LANG[language]))
            for alt in range(2):
                for flash in range(2):
                    for value in range(256):
                        code = value
                        if not alt and 64 <= value < 128:
                            code = (value & 63) + 128*flash
                        dots = [255 ^ b for b in base[8*code:8*code+8]]
                        if gs and code in (70, 71):
                            dots = bytes.fromhex(font.GLYPHS['return' if code == 70 else 'rule'])
                        elif gs and not 64 <= code < 96:
                            key = code % 128
                            if key < 32:
                                key += 64
                            char = replace.get(chr(key))
                            if char and char != chr(key):
                                dots = [b ^ (255 if code < 128 else 0)
                                        for b in bytes.fromhex(font.GLYPHS[char])]
                        rows.extend(f'{b:02x}' for b in dots)
    (d/'expect.hex').write_text('\n'.join(rows)+'\n')
    src = (VIDEO/'apple_video_gen.sv').read_text()
    address = re.search(r'function automatic bit [^\n]*charRomAddr\(.*?endfunction', src, re.S)[0]
    (d/'rom_tb.sv').write_text('''
module rom_tb;
    reg clk = 0;
    reg [16:0] vector;
    wire gs = vector[16];
    wire [2:0] language = vector[15:13];
    wire altchar_r = vector[12], flash_clk_w = vector[11];
    wire [7:0] dots;
    reg [7:0] expected[0:131071];
    ''' + address + '''
    wire [11:0] effective = charRomAddr(vector[10:3], vector[2:0]);
    gs_text_rom dut(.addr(effective[10:0]), .*);
    integer i;
    initial begin
        $readmemh("expect.hex", expected);
        for(i=0; i<131072; i=i+1) begin
            vector=i; #1; clk=1; #1;
            if (dots !== expected[i]) $fatal(1,"vector %h expected %h got %h",i,expected[i],dots);
            clk=0;
        end
        $display("PASS 131072 ROM rows including inverse, flash, ALTCHAR and stock bypass");
    end
endmodule
''')
    simulate(d, 'rom_tb', [VIDEO/'gs_text_rom.sv', d/'rom_tb.sv'])


def framebuffer(d):
    # Icarus cannot elaborate modports. Flatten the two ports only. Retain
    # actual RTL including the full SDRAM request FSM and line-buffer pipeline.
    src = (VIDEO/'sdram_framebuffer.sv').read_text()
    for prefix in ['fb_read_port', 'fb_write_port']:
        ports = ['input wire ready', 'input wire available', 'input wire [31:0] q',
                 'output wire [20:0] addr', 'output wire [31:0] data',
                 'output wire [3:0] byte_en', 'output wire rd', 'output wire wr',
                 'output wire burst']
        spec = ',\n'.join(f'{typ} {prefix}_{key}' for typ, key in
                          (port.rsplit(' ', 1) for port in ports)) + ','
        src = re.sub(r'mem_port_if.client\s+'+prefix+',', spec, src)
        src = src.replace(prefix+'.', prefix+'_')
    (d/'fb.sv').write_text(src)
    for mode in (320, 640, 0):
        simulate(d, 'r5_fb_tb', [d/'fb.sv', HERE/'r5_fb_tb.sv'], f'-Pr5_fb_tb.VIEW={mode}',
                 f'-Pr5_fb_tb.LATENCY={10 if mode == 640 else 18}')


if __name__ == '__main__':
    with TemporaryDirectory() as work:
        d = Path(work)
        characters(d)
        for mode, delay in [(0,0),(0,1),(320,0),(640,0)]:
            simulate(d, 'r5_edge_tb', [VIDEO/'gs_border_history.sv', HERE/'r5_edge_tb.sv'],
                     f'-Pr5_edge_tb.VIEW={mode}', f'-Pr5_edge_tb.DELAY={delay}')
        framebuffer(d)
        simulate(d, 'gs_text_history_tb', [VIDEO/'gs_border_history.sv', HERE/'history_tb.sv'])
