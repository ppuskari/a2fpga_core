# GSplus raster trace T1

Use the supplied GSplus 1.38 source archive locally. Do not commit ROM or demo disk.
Run python3 instrument.py /path/to/gsplus-main before compiling.
On Linux install X11 and Xext development headers, make, gcc, Xvfb.
From gsplus/src: make gsplus-x OBJECTS1=xdriver.o CCOPTS='-O2 -Wall' EXTRA_LIBS=-lm
Run from a private directory with ROM03 copied as ROM, disk copied as xmas.2mg,
and config.kegs containing s5d1 = xmas.2mg.
Use A2_RASTER_TRACE=/absolute/path/trace.csv xvfb-run -a /path/to/gsplus/gsplus -audio 0.
For interactive selection use a real X display or inject mouse events into Xvfb.
python3 analyze.py trace.csv

CSV tick and vbl_tick are raw emulator 16.16 slow-cycle timestamps, address is
the IO handler's location (not full CPU bus address), value is hex. Reads
currently only include C02E/F; selected writes include C022/23/29/34/35/36.
The line and horizontal cycle derived by analyze.py follow the integer
conversion in get_lines_since_vbl. They are emulator-relative, not yet
calibrated to physical VGC or FPGA scan_timer. Frame rollover and boot events
need filtering before quantitative raster reconstruction.

Local Xvfb test used an XShm-disabled driver workaround due to missing Xext
headers; standard Debian with development packages should not require it.
Loader and menu executed with supplied ROM03. Menu trace observed 355 SHR
disable writes on emulator line 190, mostly horizontal cycle 14; 238 enable
writes on line 209 and 118 on line 212. One sampled frame contained 313 C034
writes, with 21 per line on lines 196..208. These are write counts, not
necessarily distinct color changes. Split-demo trace and physical calibration
remain pending. No FPGA changes in this branch.
