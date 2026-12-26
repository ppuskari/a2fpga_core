"""Check an unpacked GS1 release against its reports and companion binaries."""
import hashlib
from pathlib import Path
import sys
import xml.etree.ElementTree as ET
from check_r9b6_timing import check

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def verify(directory):
    manifest = (directory/'SHA256SUMS').read_text().splitlines()
    for line in manifest:
        digest, name = line.split('  ', 1)
        data = (directory/name).read_bytes()
        require(hashlib.sha256(data).hexdigest() == digest, 'SHA256 mismatch '+name)
    print(f'PASS {len(manifest)} file hashes')
    check(directory/'verification/GS1-P2R2_timing.html')
    net = ET.parse(directory/'verification/combo02.xml').getroot()
    modules = {node.attrib['name'] for node in net}
    require(not any('videx' in m or 'superserial' in m for m in modules), 'Legacy block remains')
    keep = {'sg','apple_video_gen','vgc_gen','sdram_framebuffer','cyclo_detect','history',
            'apple_bus','mockingboard','gen_mb_doc_audio.bridge','ssi263_hybrid',
            'gen_uthernet2.uthernet2','hdmi','media_mailbox','a7_capture','mcu_stereo_pcm',
            'diskii','hdd','bl616_spi'}
    require(not (keep-modules), f'Missing hardware {keep-modules}')
    print('PASS retained hardware and removed card hierarchy')
    raw = (directory/'fpga/GS1-P2R2.bin').read_bytes()
    container = (directory/'fpga/GS1-P2R2.binx').read_bytes()
    n = int.from_bytes(container[:2], 'big')
    require(2 <= n <= 4096 and container[2:4]==b'//' and container[n+2:] == raw, 'Invalid BINX')
    lines = (directory/'fpga/GS1-P2R2.fs').read_bytes().splitlines()
    bits = b''.join(s.strip() for s in lines if not s.startswith(b'//'))
    require(len(bits) == len(raw)*8 and set(bits)=={48,49} and
            int(bits,2).to_bytes(len(raw),'big')==raw, 'FS mismatch')
    print('PASS identical FS, BINX and raw FPGA payloads')
    mcu = (directory/'mcu/GS1-bl616-stage2.bin').read_bytes()
    require(mcu.startswith(b'BFNP') and 65536 <= len(mcu) <= 0x1c0000, 'Unexpected Stage2 image')
    for marker in (b'GS1 NO VIDEX / SSC', b'0:/A2XBUS.TXT', b'AXPUB OPEN A7R2',
                   b'AXR A1 A5R2 DIAG', b'A5R2 ROUTE POLL ON', b'SMM NTP VERIFIED'):
        require(marker in mcu, 'Missing Stage2 marker '+repr(marker))
    print('PASS Stage2 size, header and GS1 markers')
    disk = (directory/'disk/M10-A2AUDIO-A7R7R2-UNIFIED-UI.po').read_bytes()
    require(len(disk)==8388608 and hashlib.sha256(disk).hexdigest()==
            '0fbdf2e8a91d3f5bb668b36a6aecf7f0ba877275f4dc4438b3df2d67f12949c1',
            'Wrong A7R7R2 volume')
    print('PASS exact M12 ProDOS image')

if __name__=='__main__':
    root = Path(__file__).resolve().parents[1]
    default = root if (root/'SHA256SUMS').is_file() else root/'releases/GS1'
    verify(Path(sys.argv[1]) if len(sys.argv)>1 else default)
