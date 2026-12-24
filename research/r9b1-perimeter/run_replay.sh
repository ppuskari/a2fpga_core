#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# Run in a fresh directory containing stim0..5.txt from R9B research's
# compare.py, and fta0..7.txt from prepare_fta.py. Parameters are HDL paths.
baseline="$(realpath "$1")"
candidate="$(realpath "$2")"
iverilog -g2012 -Wall -s tb -o perimeterbase.vvp "$baseline" "$here/perimeter_tb.sv"
iverilog -g2012 -Wall -s tb -o perimeterfinal.vvp "$candidate" "$here/perimeter_tb.sv"
for i in {0..5}; do
  vvp perimeterbase.vvp +stim=stim"$i".txt > allbase"$i".csv
  vvp perimeterfinal.vvp +stim=stim"$i".txt > allfinal"$i".csv
done
python3 "$here/perimeter_score.py"
iverilog -g2012 -Wall -s tb -o ftabaseline.vvp "$baseline" "$here/fta_tb.sv"
iverilog -g2012 -Wall -s tb -o ftafinal.vvp "$candidate" "$here/fta_tb.sv"
for i in {0..7}; do
  vvp ftabaseline.vvp +stim=fta"$i".txt > ftabaseline"$i".out
  vvp ftafinal.vvp +stim=fta"$i".txt > ftafinal"$i".out
  cmp ftabaseline"$i".out ftafinal"$i".out
  echo "FTA fixture $i PASS"
done
