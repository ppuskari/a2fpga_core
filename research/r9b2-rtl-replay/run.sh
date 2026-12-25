#!/usr/bin/env bash
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
here="$root/research/r9b2-rtl-replay"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C "$root" show 42885edc66efc348ebfc85476a406cfb81e8bcb3:hdl/video/gs_border_history.sv > "$work/base.sv"
git -C "$root" show a185f4cff99604e05a3b89bab424222af6b11759:hdl/video/gs_border_history.sv > "$work/candidate.sv"
python3 - "$here/fixtures.json" "$work" <<'PY'
import json,sys,pathlib
for n,events in enumerate(json.load(open(sys.argv[1]))):
 pathlib.Path(sys.argv[2],f'stim{n}.txt').write_text(''.join(f'{t} {c}\n' for t,c in events))
PY
cd "$work"
iverilog -g2012 -s tb -o base.vvp base.sv "$here/perimeter_tb.sv"
iverilog -g2012 -s tb -o final.vvp candidate.sv "$here/perimeter_tb.sv"
for i in {0..5}; do
 vvp base.vvp +stim=stim"$i".txt > allbase"$i".csv
 vvp final.vvp +stim=stim"$i".txt > allfinal"$i".csv
done
python3 "$here/perimeter_score.py"
