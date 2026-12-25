#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
base="$(cd "$here/../r9b-synchro-cyclo" && pwd)"
# Supply a pristine GSplus src directory. The original script applies the
# R9B instrumentation and builds the headless executable first.
src="$(cd "${1:?Supply pristine GSplus src directory}" && pwd)"
bash "$base/build_headless.sh" "$src"
cd "$src"
patch -p1 < "$here/video-measurement.patch"
make -j8 $(sed -n 's/^OBJECTS = //p' ldvars) compile_time.o CCOPTS='-O2 -Wno-incompatible-pointer-types -Wno-int-conversion' OBJECTS1='' XOPTS=''
gcc -O2 headless.c *.o -o gshead -lm
