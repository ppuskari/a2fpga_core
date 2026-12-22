"""Native AudioFX worker transport adapter. No local audio device required."""
import argparse
import socket
import subprocess
import threading
import sys
from pathlib import Path
from contextlib import closing
from itertools import chain
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import a2xbus_publish as pub
import a2xbus_radio as pcm
from a2xbus_capture import FORMAT,SOURCE_PCM

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--host',required=True)
    p.add_argument('--source',required=True)
    p.add_argument('--bind',default='0.0.0.0')
    p.add_argument('--port',type=int,default=48725)
    p.add_argument('--engine',required=True)
    p.add_argument('--plugin',nargs=2,action='append',default=[])
    a=p.parse_args()
    stop=threading.Event()
    cmd=[a.engine,'process']+[v for pair in a.plugin for v in pair]
    worker=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,bufsize=0)
    try:
        with closing(pub.subscribe_blocks(a.host,a.source,stop,a.port)) as blocks:
            first=next(blocks,None)
            if first is None:return
            with socket.create_connection((a.host,a.port),5,source_address=(a.bind,0)) as out:
                if out.getsockname()[0]==a.source:raise ValueError('self route')
                if pub.request(out,pub.PUBLISH,FORMAT)!=FORMAT:raise ValueError('format mismatch')
                seq=2
                for block in chain((first,),blocks):
                    if len(block)!=1024:raise ValueError('invalid PCM block')
                    worker.stdin.write(block)
                    data=bytearray()
                    while len(data)<1024:
                        part=worker.stdout.read(1024-len(data))
                        if not part:raise EOFError('native worker stopped')
                        data.extend(part)
                    out.sendall(pcm.packet(SOURCE_PCM,seq,bytes(data),flags=0))
                    seq=(seq+1)&0xffffffff
    except KeyboardInterrupt:pass
    finally:
        stop.set()
        worker.terminate()
        try:worker.wait(timeout=3)
        except subprocess.TimeoutExpired:worker.kill();worker.wait()
if __name__=='__main__':main()
