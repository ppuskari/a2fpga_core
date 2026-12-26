"""Run an isolated plugin creation probe with a thread limit and timeout."""
import argparse, subprocess, sys, time, os
from relay import thread_count
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--engine',required=True)
    p.add_argument('--shell',required=True)
    p.add_argument('--uid',required=True,type=int)
    p.add_argument('--timeout',type=float,default=30)
    p.add_argument('--max-threads',type=int,default=256)
    p.add_argument('--skip-midi-mapping',action='store_true')
    a=p.parse_args()
    env=os.environ.copy()
    if a.skip_midi_mapping:env['AUDIOFX_SKIP_MIDI_MAPPING']='1'
    else:env.pop('AUDIOFX_SKIP_MIDI_MAPPING',None)
    if a.timeout<=0 or a.max_threads<1:p.error('positive limits required')
    with subprocess.Popen([a.engine,'probe',a.shell,str(a.uid)],stdin=subprocess.DEVNULL,env=env) as child:
        start=time.monotonic()
        last=-1
        try:
            while child.poll() is None:
                if sys.platform=='win32':
                    n=thread_count(child.pid)
                    if last<0 or abs(n-last)>=16:
                        print(f'[THREADS] {time.monotonic()-start:.2f}s: {n}',file=sys.stderr,flush=True)
                        last=n
                    if n>=a.max_threads:
                        print(f'[WATCHDOG] {n} threads; terminating',file=sys.stderr,flush=True)
                        return 4
                if time.monotonic()-start>=a.timeout:
                    print('[WATCHDOG] timeout',file=sys.stderr,flush=True)
                    return 5
                time.sleep(.2)
            return child.returncode
        finally:
            if child.poll() is None:child.kill();child.wait()
if __name__=='__main__':sys.exit(main())
