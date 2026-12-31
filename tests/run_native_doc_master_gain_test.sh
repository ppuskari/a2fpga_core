#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Icarus lacks support for the upstream SystemVerilog interfaces.
# Compile the actual production module, not a separately maintained model.
sed -n '/^module native_doc_master_gain/,$p' hdl/sound/sound_glu.sv > "$tmp/gain.sv"
iverilog -g2012 -s native_doc_master_gain_tb -o "$tmp/test" "$tmp/gain.sv" tests/native_doc_master_gain_tb.sv
vvp "$tmp/test"
if [[ $# -gt 0 ]]; then
    iverilog -g2012 -s native_doc_master_gain_replay_tb -o "$tmp/replay" "$tmp/gain.sv" tests/native_doc_master_gain_replay_tb.sv
    for trace in "$@"; do vvp "$tmp/replay" "+trace=$trace"; done
fi
