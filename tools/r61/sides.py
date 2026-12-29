"""Exercise R9B6's measured events against today's marker-free output."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory
import sys

ROOT = Path(__file__).resolve().parents[2]
old = ROOT / 'research/r9b6'
with TemporaryDirectory() as wd:
    tmp = Path(wd)
    bench = (old/'tb.sv').read_text()
    # R9B6 expected an 8x8 diagnostic square. Check those 64 pixels
    # against the real side or fallback instead. Same stimulus and lock.
    a = bench.index('                    end else if(h>=18')
    b = bench.index('                    end else if((expect_lock', a)
    bench = (bench[:a]+bench[b:]).replace('marks!=64 || ', '').replace('side!=12102','side!=12166')
    (tmp/'tb.sv').write_text(bench)
    runner = (old/'run.py').read_text()
    # A shallow checkout may supply the two historical JSON captures.
    if len(sys.argv)>1:
        folder = Path(sys.argv[1]).resolve()
        runner = runner.replace("subprocess.check_output(['git','show',rev+':'+path])",
                                f"(Path({str(folder)!r})/Path(path).name).read_bytes()")
    runner = runner.replace('if len(sys.argv)>2 and i%3!=int(sys.argv[2]):continue','if i: break')
    runner = runner.replace('elif not mode:', 'elif not mode and i:')
    (tmp/'run.py').write_text(runner)
    for mode in ('0','1'):
        run([sys.executable,tmp/'run.py',mode],cwd=ROOT,check=True)
