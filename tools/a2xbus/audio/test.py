from render import render, events
from demo import speech
import wave, struct, tempfile
from pathlib import Path


def run(data, chips=2):
    with tempfile.TemporaryDirectory() as td:
        f = Path(td)/"test.wav"
        n = render(data,f,chips,250)
        with wave.open(str(f)) as w:
            assert (w.getnchannels(),w.getsampwidth(),w.getframerate(),w.getnframes()) == (2,2,48000,n)
            return struct.unpack("<%dh"%(2*n),w.readframes(n))


for chips in [2,4]:
    for c in range(chips):
        x=run(f"0 {c} 0 145\n0 {c} 7 62\n0 {c} 8 15\n".encode(),chips)
        side=x[c%2::2]
        assert max(side)>500 and not any(x[1-c%2::2])
        hz=4*sum(a<=0<b for a,b in zip(side,side[1:]))
        assert abs(hz-440.83*chips/2)<6, hz
        print(chips,c,hz,"Hz")
x=run(speech)
assert max(x)>200 and x[::2]==x[1::2] and max(map(abs,x[-1000:]))<5
env=b"0 0 7 63\n0 0 8 16\n0 0 11 35\n0 0 13 9\n"
assert run(env+b"50000 0 13 9\n")[4800:8000]!=run(env)[4800:8000]
def pair(r,v):
    return (6<<44)|(3<<42)|(r<<36)|(v<<28)|(r<<24)|(v<<16)|768
trace=b"MBT2"+bytes([48,4,0,2])+struct.pack("<4Q",pair(0,145),pair(7,62),pair(8,15),(200<<48)|(6<<44))
x=run(trace)
assert x[::2]==x[1::2] and max(x)>500 and max(map(abs,x[-500:]))<3
for bad in [trace[:-1],trace[:4]+b'4'+trace[5:],b"0 2 0 1",b"1 0 0 0\n0 0 0 0"]:
    try: run(bad)
    except ValueError: pass
    else: raise AssertionError(bad)
print("PASS")
