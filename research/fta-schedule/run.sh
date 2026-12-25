#!/usr/bin/env bash
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
here="$root/research/fta-schedule"
candidate="$root/research/border-schedule/candidate.sv"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
git -C "$root" show a185f4cff99604e05a3b89bab424222af6b11759:hdl/video/gs_border_history.sv > "$work/base.sv"
python3 - "$here/fixtures.json" "$work" <<'PY'
import json,sys,pathlib
for n,events in enumerate(json.load(open(sys.argv[1]))):
 p=pathlib.Path(sys.argv[2])
 (p/f'fta{n}.txt').write_text(''.join(f'{t} {a} {v}\n' for t,a,v in events))
 (p/f'stim{n}.txt').write_text(''.join(f'{t} {v&15}\n' for t,a,v in events if a==52))
PY
cd "$work"
iverilog -g2012 -s tb -o base.vvp base.sv "$here/fta_tb.sv"
iverilog -g2012 -s tb -o final.vvp "$candidate" "$here/fta_tb.sv"
for i in {0..7}; do
 vvp base.vvp +stim=fta"$i".txt > allbase"$i".csv
 vvp final.vvp +stim=fta"$i".txt > allfinal"$i".csv
done
python3 "$here/score.py"
