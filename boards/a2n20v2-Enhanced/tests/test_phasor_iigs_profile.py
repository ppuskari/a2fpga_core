"""Preprocessor smoke test of the explicit IIgs-only Videx omission.

Requires Icarus Verilog (preprocessor only; Gowin elaboration/P&R is separate).
"""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--iverilog', default='iverilog')
args = p.parse_args()
hdl = Path(__file__).resolve().parents[1] / 'hdl'
with tempfile.TemporaryDirectory() as td:
    outputs = []
    for name, defines in [('full', []), ('iigs', ['-DPHASOR_SLOT_IIGS_NO_VIDEX'])]:
        out = Path(td) / name
        subprocess.run([args.iverilog, '-g2012', '-E', f'-I{hdl}', *defines,
                        '-o', str(out), str(hdl / 'top_fb.sv')], check=True)
        outputs.append(re.sub(r'//[^\n]*', '', out.read_text()))
full, iigs = outputs
for pattern in (r'\bvidex_card\s*#\s*\(', r'\bvidex_gen\s+videx_gen\s*\('):
    assert re.search(pattern, full), pattern
    assert not re.search(pattern, iigs), pattern
for snippet in ("wire use_videx_r = 1'b0;", "wire videx_mode_w = 1'b0;",
                "assign videx_rd = 1'b0;", 'assign wide_ps.active = vgc_ps.active;',
                'assign wide_ps.r = vgc_ps.r;', 'assign wide_ps.g = vgc_ps.g;',
                'assign wide_ps.b = vgc_ps.b;'):
    assert snippet in iigs, snippet
for instance in ('scan_timer #(', 'vgc_gen #(', 'Mockingboard #(',
                 'mb_doc_bridge #(', 'ssi263_hybrid_bridge #(',
                 'mcu_stereo_pcm_bridge #(', 'bl616_spi_connector #('):
    assert instance in full and instance in iigs, instance
print('PASS full Videx preserved; IIgs-only Videx omitted; native video/audio instances retained')
