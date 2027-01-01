#!/usr/bin/env python3
"""Assemble a hash-manifested M13 kit without using tracked historical artifacts.

No firmware is programmed. For an FPGA artifact, require the timing report
and Gowin log for that exact build, plus an explicitly supplied known hash.
Hardware acceptance is a separate, explicit SHA-256 assertion by the tester.
Without an FPGA, the result is a support kit, not a flashable pair.
"""
import argparse
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parent.parent
BASE = 'b07d62ededeef5625ab70b6a1cdadaaf855f4363'
DISK_SHA = '0fbdf2e8a91d3f5bb668b36a6aecf7f0ba877275f4dc4438b3df2d67f12949c1'
SDK = 'f63a66573fecd4ecbb53f68097b63e50c4631c82'
APPS = ('A2MEDIA.SYSTEM', 'A2MOD.BIN', 'A2NTP.BIN', 'A2RADIO.BIN',
        'A2MOD.SYSTEM', 'A2RADIO.SYSTEM', 'NTPDIAG.SYSTEM', 'NTPR5.SYSTEM')

def sha(data):
    return hashlib.sha256(data).hexdigest()

def checked_file(path, expected):
    b = path.read_bytes()
    if sha(b) != expected.lower():
        raise SystemExit(f'Hash mismatch: {path}; actual {sha(b)}')
    return b

def git(*args):
    return subprocess.check_output(['git', '-C', str(ROOT), *args])

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--disk', type=Path, required=True)
    p.add_argument('--stage2', type=Path, required=True)
    p.add_argument('--stage2-sha256', required=True)
    p.add_argument('--stage2-gateway', required=True)
    p.add_argument('--stage2-log', type=Path, required=True)
    p.add_argument('--fpga', type=Path)
    p.add_argument('--fpga-sha256')
    p.add_argument('--fpga-timing', type=Path)
    p.add_argument('--fpga-log', type=Path)
    p.add_argument('--hardware-validated-sha256', help='Exact hash explicitly confirmed by hardware tester')
    p.add_argument('--verification', type=Path, help='Directory of current verification .log and .exit files')
    p.add_argument('--out', type=Path, required=True)
    a = p.parse_args()
    gw = str(ipaddress.IPv4Address(a.stage2_gateway))
    if gw == '0.0.0.0':
        p.error('This kit expects an explicit remote-enabled example/profile endpoint')
    if bool(a.fpga) != bool(a.fpga_sha256 and a.fpga_timing and a.fpga_log):
        p.error('Supply --fpga, --fpga-sha256, --fpga-timing AND --fpga-log together')
    if a.hardware_validated_sha256 and not a.fpga:
        p.error('Hardware confirmation requires the actual FPGA artifact')
    if a.out.exists():
        p.error('Output exists; use a new name')
    # Only the immutable R70B source (except generated timestamp) is supported.
    changed = git('diff', '--name-only', BASE, '--', 'hdl', 'boards/a2n20v2-Enhanced/hdl',
                  'boards/a2n20v2-Enhanced/src', 'boards/a2n20v2-Enhanced/a2n20v2_enhanced_fb.gprj').decode().splitlines()
    changed = [x for x in changed if not x.endswith('/datetime.svh')]
    if changed:
        raise SystemExit('Unexpected source changes since R70B: ' + ', '.join(changed))
    files = {}
    def add(name, data):
        if name in files:
            raise ValueError('duplicate file ' + name)
        files[name] = data
    disk = checked_file(a.disk, DISK_SHA)
    sys.path.insert(0, str(ROOT/'clients/player-recovery'))
    from package import root, extract
    _, _, ents, _, _ = root(disk)
    add('disk/M10-A2AUDIO-A7R7R2-UNIFIED-UI.po', disk)
    catalog = {}
    for name in APPS:
        data = extract(disk, ents[name])
        pos = ents[name]
        catalog[name] = {'size': len(data), 'sha256': sha(data),
                         'type': f'{disk[pos+16]:02X}',
                         'aux': f'{int.from_bytes(disk[pos+31:pos+33], "little"):04X}'}
        add('disk/apps/'+name, data)
    add('disk/apps/catalog.json', (json.dumps(catalog, indent=2)+'\n').encode())
    stage = checked_file(a.stage2, a.stage2_sha256)
    log = a.stage2_log.read_text(errors='replace')
    if (not 100_000 < len(stage) < 0x3C0000 or stage[:4] != b'BFNP'
            or 'Built target combine' not in log):
        raise SystemExit('Not a completed Stage2 build')
    for marker in (f'M9 A2XBus endpoint {gw}:48721', f'M9 radio endpoint {gw}:48722',
                   f'A7 local-core publication {gw}:48725', 'A3 remote route polling: 1'):
        if marker not in log:
            raise SystemExit('Missing Stage2 build marker: '+marker)
    add('mcu/bl616-stage2.bin', stage)
    # Compact proof, not SDK output or source paths from a full verbose build.
    add('verification/stage2-build-summary.txt', ('\n'.join(
        line for line in log.splitlines()
        if any(s in line for s in ('M9 A2XBus endpoint', 'M9 radio endpoint',
                                 'A7 local-core publication', 'remote route polling',
                                 'Memory region', 'Built target combine'))
    )+'\n').encode())
    fpga_status = 'not included; obtain exact accepted P1R2 image from tester'
    if a.fpga:
        data = checked_file(a.fpga, a.fpga_sha256)
        flow = a.fpga_log.read_text(errors='replace')
        if len(data) < 100_000 or 'M3_GOWIN_TCL_COMPLETED' not in flow or re.search(
            r'^\s*(ERROR|FATAL|M3_GOWIN_TCL_FAILED|invalid command name)\b|\b[1-9]\d* unrouted nets',
            flow, re.M|re.I):
            raise SystemExit('Unverified FPGA build log')
        result = subprocess.check_output([sys.executable, str(ROOT/'tools/check_r9b6_timing.py'),
                                          str(a.fpga_timing)])
        if a.hardware_validated_sha256:
            if sha(data) != a.hardware_validated_sha256.lower():
                raise SystemExit('Hardware-tested SHA-256 does not match the artifact')
            fpga_status = 'hardware tester confirmed exact SHA-256'
        else:
            fpga_status = 'timing-clean rebuild; not hardware-tested'
        add('fpga/R70B-Standard-P1R2.fs', data)
        add('verification/fpga-timing.html', a.fpga_timing.read_bytes())
        add('verification/fpga-timing-check.txt', result)
        add('verification/fpga-build.log', a.fpga_log.read_bytes())
    # Tracked sources only; exclude previous zip and compiled examples.
    for rel in git('ls-files','-z','tools/a2xbus','LICENSE','LICENSES').decode().split('\0'):
        if rel and not rel.endswith('.zip'):
            add(rel, (ROOT/rel).read_bytes())
    for rel in ('docs/releases/M13-R70B-BUILD.md', 'docs/releases/M13-R70B-USER.md',
                'deployment/M13-R70B/README.md'):
        add(rel, (ROOT/rel).read_bytes())
    if a.verification:
        for file in sorted(a.verification.iterdir()):
            if file.name.endswith(('.log','.exit')):
                add('verification/'+file.name, file.read_bytes())
    add('START-HERE.md', ('''# M13 R70B integrated kit

Read [release status](deployment/M13-R70B/README.md) first, then the
[build/install guide](docs/releases/M13-R70B-BUILD.md) and
[user guide](docs/releases/M13-R70B-USER.md).

FPGA: '''+fpga_status+'''

Stage2: compile-verified example endpoint '''+gw+'''; rebuild for your LAN.
Use SRAM for new FPGA tests; keep the signed Stage1 intact and preserve your
known working firmware pair. The kit includes host source and the disk.
For full FPGA and BL616 source, clone the release branch at the release commit:
https://github.com/ppuskari/a2fpga_core/tree/petar/m13-integrated-r70b

Review manifest.json and SHA256SUMS.txt. Source-only rack: compile with
VS 2022/CMake as described. Do not use historical tracked build binaries.
''').encode())
    manifest = {
        'release': 'M13-R70B', 'fpga_source': BASE, 'fpga_variant': 'Standard P1R2',
        'fpga_status': fpga_status, 'build_stamp': '20261228160000',
        'mcu': {'source': BASE, 'sdk_commit': SDK, 'chip': 'BL616', 'board': 'bl616dk',
                'stage2_offset': '0x40000', 'gateway_ipv4': gw, 'remote_route': 1,
                'hardware_tested': False},
        'disk_source': 'prior M12 R9B6 integration kit, byte-identical A7R7R2 support disk',
        'host': 'A7R7R2 / AudioFX R6-R1 / M11-A2, source; build Windows rack locally',
        'files': {name: {'size': len(data), 'sha256': sha(data)} for name,data in sorted(files.items())}
    }
    add('manifest.json', (json.dumps(manifest, indent=2)+'\n').encode())
    add('SHA256SUMS.txt', ''.join(f'{sha(data)}  {name}\n' for name,data in sorted(files.items())).encode())
    a.out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(a.out, 'x', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name,data in sorted(files.items()):
            info = zipfile.ZipInfo('M13-R70B/'+name, date_time=(2027,1,1,0,0,0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            z.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    with zipfile.ZipFile(a.out) as z:
        assert z.testzip() is None
        for name,data in files.items():
            assert sha(z.read('M13-R70B/'+name)) == sha(data)
    print(f'{a.out}: {a.out.stat().st_size} bytes SHA256 {sha(a.out.read_bytes())}')
    print(fpga_status)

if __name__ == '__main__':
    main()
