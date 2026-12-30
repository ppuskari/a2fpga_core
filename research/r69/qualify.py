"""Replay the GS Squared trace against the actual R69 qualifier."""
import csv, pathlib, subprocess, sys, tempfile
root=pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as tmp:
    d=pathlib.Path(tmp)
    subprocess.run(['iverilog','-g2012','-s','qualify_tb','-o',str(d/'qualify'),
                    str(root/'hdl/video/gs_border_history.sv'),
                    str(root/'research/r69/qualify_tb.sv')],check=True)
    for start,modes in [(30,range(5)),(150,[0])]:
        with open(sys.argv[1]) as f,(d/'events').open('w') as out:
            for r in csv.DictReader(f):
                k=int(r['frame'])-start
                if k>3: break
                if k>=0: print(k*262+int(r['line']),(int(r['h'])+1)*53,int(r['address']=='c034'),int(r['new'],16),file=out)
        for mode in modes:
            subprocess.run(['vvp','qualify',f'+mode={mode}'],cwd=d,check=True)
