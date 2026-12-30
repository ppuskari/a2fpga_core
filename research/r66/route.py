"""Summarize post-route area, Fmax, setup and hold for matched Gowin runs."""
import html
import re
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[2]


def summary(directory):
    base = directory / 'a2n20v2_enhanced_fb'
    timing = Path(str(base) + '_tr_content.html')
    rpt = Path(str(base) + '.rpt.txt').read_text(errors='replace')
    print(directory,flush=True)
    for name in ('Logic','Register','CLS','BSRAM','DSP'):
        print(name, re.search(r'^ +'+name+r' +\|\s*([.\d/]+)',rpt,re.M)[1])
    raw = timing.read_text(errors='replace')
    for cut in ('Setup','Hold'):
        table=raw.split('name="'+cut+'_Slack_Table">',1)[1].split('</table>',1)[0]
        paths=[]
        for tr in re.findall(r'<tr.*?>(.*?)</tr>',table,re.S):
            cells=re.findall(r'<td.*?>(.*?)</td>',tr,re.S)
            if cells:
                paths.append([html.unescape(re.sub('<[^>]*>','',v)).strip() for v in cells])
        worst=min(paths,key=lambda a:float(a[1]))
        print(cut, worst[1], 'ns', worst[2], 'to', worst[3])
        obs=[p for p in paths if any('history/' in name or 'sdram_framebuffer/' in name for name in p[2:4])]
        print('History or framebuffer paths in worst',len(paths),':',len(obs))
        if obs:
            print('Worst of these',obs[0][1:4])
    sys.stdout.flush()
    return subprocess.run([sys.executable,root/'tools/check_r9b6_timing.py',timing]).returncode


if __name__=='__main__':
    if len(sys.argv)<2:
        sys.exit('Usage: route.py board/impl/pnr [second/board/impl/pnr ...]')
    sys.exit(max(summary(Path(arg)) for arg in sys.argv[1:]))
