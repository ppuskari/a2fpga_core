#!/usr/bin/env bash
# Compare the exact R9B7 baseline and current guarded framebuffer.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
baseline=605dab303b48d3de3832d86b44fd2ec84c284586
git -C "$root" show "$baseline:hdl/video/sdram_framebuffer.sv" > "$work/orig.sv" ||
    git -C "$root" show 6cf4d6a:hdl/video/sdram_framebuffer.sv > "$work/orig.sv"
v="${VERILATOR:-verilator}"
for variant in orig guard; do
    fb="$work/orig.sv"
    [[ "$variant" == guard ]] && fb="$root/hdl/video/sdram_framebuffer.sv"
    "$v" --binary --timing -CFLAGS -std=c++20 -Wno-fatal --top-module tb -j 4 \
        --Mdir "$work/$variant" "$root/hdl/memory/mem_port_if.sv" \
        "$root/hdl/sdram/mem_port_cdc.sv" "$root/hdl/sdram/sdram.sv" \
        "$root/hdl/sdram/sdram_ports.sv" "$fb" "$root/research/r9b9/tb.sv" \
        >"$work/$variant.compile.log" 2>&1 || { cat "$work/$variant.compile.log"; exit 1; }
    run() {
        echo "$variant $*"
        local strict=()
        [[ "$variant" == guard ]] && strict=(+strict)
        "$work/$variant/Vtb" "${strict[@]}" "$@"
    }
    # Nominal, phase-offset, independently skewed payloads, text and SHR.
    for phase in 5 6 7; do
        for pair in '0 0' '2 0' '5 0' '0 2' '0 5' '8 1'; do
            read -r data strobe <<< "$pair"
            run +phase="$phase" +data_skew="$data" +strobe_skew="$strobe" +traffic=2 +start=68640
        done
    done
    run +phase=6 +addr_skew=0 +data_skew=3 +strobe_skew=0 +traffic=2 +start=68640
    run +phase=6 +addr_skew=3 +data_skew=0 +strobe_skew=0 +traffic=2 +start=68640
    run +phase=6 +addr_skew=2 +data_skew=2 +strobe_skew=0 +traffic=2 +start=68640
    run +phase=6 +addr_skew=0 +data_skew=3 +strobe_skew=0 +traffic=2 +start=75504 +width=560 +lines=192
    run +phase=5 +addr_skew=0 +data_skew=0 +strobe_skew=0 +traffic=2 +start=75504 +width=560 +lines=192
    run +phase=6 +addr_skew=6 +data_skew=3 +strobe_skew=0 +traffic=2 +start=68641
done
