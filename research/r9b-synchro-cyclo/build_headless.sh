#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$1"
# Start with pristine GSplus src tree from the supplied archive.
patch -p1 < "$here/gsplus-raster.patch"
cp "$here/headless.c" headless.c
make -j8 $(sed -n 's/^OBJECTS = //p' ldvars) compile_time.o CCOPTS='-O2 -Wno-incompatible-pointer-types -Wno-int-conversion' OBJECTS1='' XOPTS=''
gcc -O2 headless.c *.o -o gshead -lm
