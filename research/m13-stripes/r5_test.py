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


def controls(d):
    # Exercise the actual synchronous logic without Icarus interface ports.
    mem = (ROOT/'hdl/memory/apple_memory_sdram.sv').read_text()
    start = mem.index('    always @', mem.index('// Snoop LANGSEL'))
    lang = mem[start:mem.index('    // capture the soft switches',start)]
    lang = lang.replace('a2bus_if.', '').replace('a2mem_if.', '')
    board = (ROOT/'boards/a2n20v2-Enhanced/hdl/top.sv').read_text()
    pack = board[board.index('    wire narrow_shr'):board.index('    wire fb_we_mux_w')]
    (d/'control_tb.sv').write_text('''
module control_tb;
    localparam GS_VIEW=320;
    reg clk_logic=0, device_reset_n=0, write_strobe=0, m2sel_n=0;
    reg [2:0] GS_LANGUAGE;
    reg [7:0] data;
    reg [15:0] addr;
    wire clk_logic_w=clk_logic, device_reset_n_w=device_reset_n;
    reg use_vgc_r=1, use_videx_r=0, vgc_fb_vsync_w=0, vgc_fb_we_w=0;
    always #5 clk_logic=~clk_logic;
    ''' + lang + pack + '''
    integer i;
    initial begin
        @(negedge clk_logic);
        if (GS_LANGUAGE!==0) $fatal(1,"reset");
        device_reset_n=1; addr=16'hc02b; write_strobe=1;
        for(i=0;i<256;i=i+1) begin
            data=i; @(negedge clk_logic);
            if(GS_LANGUAGE!==(i[3] ? i[7:5] : 3'd0)) $fatal(1,"langsel");
        end
        data=0; m2sel_n=1; @(negedge clk_logic);
        if(GS_LANGUAGE!==7) $fatal(1,"M2SEL");
        m2sel_n=0; write_strobe=0; @(negedge clk_logic);
        if(GS_LANGUAGE!==7) $fatal(1,"read changed bank");
        write_strobe=1; addr=16'hc02c; @(negedge clk_logic);
        if(GS_LANGUAGE!==7) $fatal(1,"neighbor changed bank");
        for(i=0;i<1280;i=i+1) begin
            vgc_fb_we_w=1; #1;
            if(wide_we!==!i[0]) $fatal(1,"bad pair at %d",i);
            @(negedge clk_logic); vgc_fb_we_w=0;
            repeat(i%5) @(negedge clk_logic);
        end
        use_videx_r=1; vgc_fb_we_w=1;
        repeat(32) begin
            @(negedge clk_logic); if (!wide_we) $fatal(1,"Videx was compacted");
        end
        $display("PASS all LANGSEL writes, M2SEL/read/neighbor isolation, 320 pair selection and Videx");
        $finish;
    end
endmodule
''')
    simulate(d, 'control_tb', [d/'control_tb.sv'])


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

    # A synthetic eight-bank dump tests orientation and deduplication.
    # This is not a claim of having verified a physical character ROM.
    banks = bytearray(16384)
    for bank in range(8):
        for key in range(32,128):
            code=key+128
            addr=2048*bank+8*code
            banks[addr:addr+8]=bytes(x^255 for x in base[code*8:code*8+8])
    for lookup, name in font.substitutions(None):
        code=lookup&127
        if lookup>=128:
            code+=128
        addr=(lookup//128)*2048+code*8
        banks[addr:addr+8]=bytes.fromhex(font.GLYPHS[name])
    for filename, content in font.build(banks):
        path=d/'video'/filename if filename.endswith('.svh') else d/filename
        path.parent.mkdir(exist_ok=True)
        path.write_text(content)
    # Current directory comes before -I in Icarus, selecting the test map.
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
        controls(d)
        characters(d)
        simulate(d, "r5_capture_tb", [VIDEO/"gs_border_history.sv", HERE/"r5_capture_tb.sv"])
        for mode, delay in [(0,0),(0,1),(320,0),(640,0)]:
            simulate(d, 'r5_edge_tb', [VIDEO/'gs_border_history.sv', HERE/'r5_edge_tb.sv'],
                     f'-Pr5_edge_tb.VIEW={mode}', f'-Pr5_edge_tb.DELAY={delay}')
        framebuffer(d)
        simulate(d, 'gs_text_history_tb', [VIDEO/'gs_border_history.sv', HERE/'history_tb.sv'])
