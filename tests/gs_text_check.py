"""Generate an isolated color-path test for iverilog. Run from the repo root.
Exercises the actual C022 latch logic and conversion functions with modeled
palette lookup and an ideal memory round trip. No claim about pin timing.
"""
from pathlib import Path
import re

def read(path):
    return Path(path).read_text(encoding="utf-8")

def palette(src, key):
    body = src.split(key, 1)[1].split("};", 1)[0]
    entries = re.findall(r"12'h([0-9a-fA-F]{3})", body)
    assert len(entries) == 32
    return entries[16:]

top = read("boards/a2n20v2-Enhanced/hdl/top.sv")
fg = palette(read("hdl/video/apple_video_gen.sv"), "palette_rgb_r[0:31]")
border = palette(top, "assign border_palette_w =")
assert "a2bus_if.sw_gs && use_vgc_r && !use_videx_r && !video_control_if.enable" in top
mem = read("hdl/memory/apple_memory_sdram.sv")
pos = mem.index("16'hC022")
latch = mem[mem.rindex("always @",0,pos):mem.index("end\n    end", pos)+11]
fb = read("hdl/video/sdram_framebuffer.sv")
print("""module colors;
localparam COLOR_BITS=18;
reg clk_logic=0,device_reset_n=1,write_strobe=0;
reg [15:0] addr;
reg [7:0] data;
reg [3:0] TEXT_COLOR,BACKGROUND_COLOR;
reg [11:0] active [0:15], border [0:15];
integer i;
always #5 clk_logic=~clk_logic;
""")
print(latch.replace("a2bus_if.", "").replace("a2mem_if.", ""))
print(fb[fb.index("function automatic [15:0] rgb666_to_565"):fb.index("// Test pattern: configurable")])
print("""function automatic [23:0] show(input [11:0] c);
    return torgb(rgb565_to_666(rgb666_to_565({c[11:8],2'b00,c[7:4],2'b00,c[3:0],2'b00})));
endfunction
initial begin""")
for i,(a,b) in enumerate(zip(fg,border)):
    print(f"active[{i}]=12'h{a}; border[{i}]=12'h{b};")
print("""
    device_reset_n=0; #10;device_reset_n=1;
    if ({TEXT_COLOR,BACKGROUND_COLOR}!==8'hf0) $fatal(1,"reset");
    for(i=0;i<256;i=i+1) begin
        write_strobe=1; addr=16'hc022; data=i; #10;
        addr=16'hc034; data=~i; #10;
        if ({TEXT_COLOR,BACKGROUND_COLOR}!==i[7:0]) $fatal(1,"latch");
        if (show(active[TEXT_COLOR])!==show(border[i[7:4]]) ||
            show(active[BACKGROUND_COLOR])!==show(border[i[3:0]])) $fatal(1,"palette");
        if(i==246) begin
            if(active[TEXT_COLOR]!==12'hfff || active[BACKGROUND_COLOR]!==12'h22f)
                $fatal(1,"control panel");
            $display("F6 text=%h background=%h border6=%h",show(active[TEXT_COLOR]),
                show(active[BACKGROUND_COLOR]),show(border[6]));
        end
    end
    $display("PASS 256 C022 values and C034 isolation");
    $finish;
end
endmodule""")
