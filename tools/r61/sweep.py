"""Sweep one KEGS slow line of initial phases and summarize raster writes."""
import csv
import hashlib
import io
from pathlib import Path
from subprocess import check_output
import sys

demo = Path(sys.argv[2])
if hashlib.sha256(demo.read_bytes()).hexdigest() != '7eeeb68b339e4ecec36d81683d4357395ccdeae7b872bc233193b02670fa5a93':
    raise SystemExit('Expected the 6250-byte TLP.DEMO build pinned in README.md')
events = {}
for phase in range(65):
    result = check_output([sys.argv[1], demo, str(phase), '6'])
    if not phase:
        assert result == Path(__file__).with_name('tlp.csv').read_bytes()
    for visit in range(1,7):
        records = [r for r in csv.DictReader(io.StringIO(result.decode())) if int(r['pass'])==visit]
        assert len(records)==236
        for no, r in enumerate(records,1):
            key = (no,r['pc'],r['address'],r['new'],r['next_text_dst'])
            events.setdefault(key,set()).add((int(r['line']),int(r['h65'])))
assert len(events)==236
writer = csv.writer(sys.stdout, lineterminator='\n')
writer.writerow(['event','pc','address','data','next_text_dst','line','h65_min','h65_max','observed_h65'])
for key, positions in events.items():
    rows = {v for v,h in positions}
    for line in sorted(rows):
        hs = sorted(h for v,h in positions if v==line)
        writer.writerow([*key,line,min(hs),max(hs),' '.join(map(str,hs))])
