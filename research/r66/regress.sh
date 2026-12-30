#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/../.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
run_case() {
    local top=$1 src=$2
    shift 2
    iverilog -g2012 -s "$top" -o "$temp/sim" "$@" hdl/video/gs_border_history.sv "$src"
    vvp "$temp/sim" +trace=research/r66/mixed-fixture.txt
}
run_case r5_capture_tb research/m13-stripes/r5_capture_tb.sv
for view in 0 320 640; do
    for delay in 0 1; do
        run_case r5_edge_tb research/m13-stripes/r5_edge_tb.sv -Pr5_edge_tb.VIEW="$view" -Pr5_edge_tb.DELAY="$delay"
    done
done
# Compare the R68 midpoint to both hardware-tested endpoints.
git show 8daa729fef70dc9e686b45161d86574d3e519e0b:hdl/video/gs_border_history.sv |
    sed -e 's/module gs_border_history #(/module gs_border_history_r66 #(/' \
        -e 's/module gs_cyclo_detect (/module gs_cyclo_detect_r66 (/' > "$temp/base.sv"
git show f72171abfd1f7d93f67695c941242e20cfc6f462:hdl/video/gs_border_history.sv |
    sed -e 's/module gs_border_history #(/module gs_border_history_r67 #(/' \
        -e 's/module gs_cyclo_detect (/module gs_cyclo_detect_r67 (/' > "$temp/late.sv"
run_case mixed_rails_tb research/r68/mixed_rails_tb.sv "$temp/base.sv" "$temp/late.sv"
run_case gs_text_history_tb research/m13-stripes/history_tb.sv
