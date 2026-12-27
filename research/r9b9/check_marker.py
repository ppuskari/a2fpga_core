"""Compare the R9B9A marker to its original gate over the entire VIC 2 frame."""
from pathlib import Path
rtl = (Path(__file__).resolve().parents[2] / "hdl/video/sdram_framebuffer.sv").read_text()
assert "parameter CYCLO_MARKER = 0" in rtl
assert "marker <= hdmi_cx[10:3] == 8'd2 && hdmi_cy[9:3] == (CYCLO_MARKER ? 7'd12 : 7'd80);" in rtl
for enabled in (False, True):
    hits = 0
    for y in range(525):
        for x in range(858):
            actual = (x >> 3) == 2 and (y >> 3) == (12 if enabled else 80)
            expected = enabled and 16 <= x < 24 and 96 <= y < 104
            assert actual == expected
            hits += actual
    print("marker", enabled, "hits", hits)
