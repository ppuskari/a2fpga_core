"""Run an isolated plugin creation probe with a thread limit and timeout."""
import argparse, subprocess, sys, time
from relay import thread_count
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--engine',required=True)
    p.add_argument('--shell',required=True)
    p.add_argument('--uid',required=True,type=int)
    p.add_argument('--timeout',type=float,default=30)
    p.add_argument('--max-threads',type=int,default=256)
    a=p.parse_args()
    if a.timeout<=0 or a.max_threads<1:p.error('positive limits required')
    with subprocess.Popen([a.engine,'probe',a.shell,str(a.uid)],stdin=subprocess.DEVNULL) as child:
        start=time.monotonic()
        try:
            while child.poll() is None:
                if sys.platform=='win32':
                    n=thread_count(child.pid)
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
