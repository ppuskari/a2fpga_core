"""Native AudioFX worker transport adapter. No local audio device required."""
import argparse
import os
import socket
import subprocess
import threading
import sys
import ctypes
from ctypes import wintypes
from pathlib import Path
from contextlib import closing
from itertools import chain
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import a2xbus_publish as pub
import a2xbus_radio as pcm
from a2xbus_capture import FORMAT,SOURCE_PCM

def thread_count(pid):
    # Toolhelp snapshot, independent of the native worker and its GUI.
    class Entry(ctypes.Structure):
        _fields_ = [('size',wintypes.DWORD),('usage',wintypes.DWORD),
                    ('tid',wintypes.DWORD),('owner',wintypes.DWORD),
                    ('base',wintypes.LONG),('delta',wintypes.LONG),('flags',wintypes.DWORD)]
    k=ctypes.WinDLL('kernel32',use_last_error=True)
    k.CreateToolhelp32Snapshot.argtypes=[wintypes.DWORD,wintypes.DWORD]
    k.CreateToolhelp32Snapshot.restype=wintypes.HANDLE
    for fn in (k.Thread32First,k.Thread32Next):
        fn.argtypes=[wintypes.HANDLE,ctypes.POINTER(Entry)]
        fn.restype=wintypes.BOOL
    k.CloseHandle.argtypes=[wintypes.HANDLE]
    h=k.CreateToolhelp32Snapshot(4,0)
    if h==ctypes.c_void_p(-1).value:raise ctypes.WinError(ctypes.get_last_error())
    try:
        e=Entry();e.size=ctypes.sizeof(e);count=0
        ok=k.Thread32First(h,ctypes.byref(e))
        while ok:
            if e.owner==pid:count+=1
            e.size=ctypes.sizeof(e)
            ok=k.Thread32Next(h,ctypes.byref(e))
        return count
    finally:k.CloseHandle(h)

def watchdog(worker,stop,limit):
    while not stop.wait(.5):
        if worker.poll() is not None:return
        try:n=thread_count(worker.pid)
        except OSError as e:
            print('AudioFX watchdog snapshot failed:',e,file=sys.stderr);continue
        if n>=limit:
            print(f'AudioFX watchdog: PID {worker.pid}, {n} threads; terminating',file=sys.stderr,flush=True)
            worker.kill()
            return

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--host',required=True)
    p.add_argument('--source',required=True)
    p.add_argument('--bind',default='0.0.0.0')
    p.add_argument('--port',type=int,default=48725)
    p.add_argument('--engine',required=True)
    p.add_argument('--plugin',nargs=2,action='append',default=[])
    p.add_argument('--max-threads',type=int,default=256,help='Windows worker thread limit; 0 disables')
    p.add_argument('--skip-midi-mapping',action='store_true',help='Experimental VST3 MIDI mapping bypass for all hosted plugins')
    a=p.parse_args()
    env=os.environ.copy()
    if a.skip_midi_mapping:env['AUDIOFX_SKIP_MIDI_MAPPING']='1'
    else:env.pop('AUDIOFX_SKIP_MIDI_MAPPING',None)
    if a.max_threads<0:p.error('max-threads must be nonnegative')
    stop=threading.Event()
    cmd=[a.engine,'process']+[v for pair in a.plugin for v in pair]
    worker=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE,bufsize=0,env=env)
    if sys.platform=="win32" and a.max_threads:
        threading.Thread(target=watchdog,args=(worker,stop,a.max_threads),daemon=True).start()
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
    except EOFError as e:print(str(e),file=sys.stderr)
    finally:
        stop.set()
        worker.terminate()
        try:worker.wait(timeout=3)
        except subprocess.TimeoutExpired:worker.kill();worker.wait()
if __name__=='__main__':main()
