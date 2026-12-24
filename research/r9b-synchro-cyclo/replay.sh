#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# Pass absolute path to the trace and the R9A7 gs_border_history.sv.
trace="$(realpath "$1")"
rtl="$(realpath "$2")"
python "$here/compare.py" "$trace"
cp "$rtl" baseline.sv
python - <<'PY'
from pathlib import Path
s=Path('baseline.sv').read_text()
assert "12'd1200" in s and "tick < 12'd132" in s and "7'd16;" in s
s=s.replace("12'd1200","12'd1109").replace("tick < 12'd132","tick < 12'd211").replace("7'd16;","((right || cap_x<40) ? 7'd10 : 7'd16);")
Path('window_trial.sv').write_text(s)
PY
iverilog -g2012 -s tb -o baseline.vvp baseline.sv "$here/replay_tb.sv"
iverilog -g2012 -s tb -o window_trial.vvp window_trial.sv "$here/replay_tb.sv"
for i in 0 1 2 3 4 5; do
  if [[ ! -e stim$i.txt ]]; then continue; fi
  vvp baseline.vvp +stim=stim$i.txt > base$i.csv &
  p1=$!
  vvp window_trial.vvp +stim=stim$i.txt > trial$i.csv &
  p2=$!
  wait "$p1"; wait "$p2"
done
python "$here/score.py"
