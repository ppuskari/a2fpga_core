from pathlib import Path
from render import render


def music(chips):
    rows = []
    def put(t,c,r,v):
        rows.append(f"{t} {c} {r} {v}\n")
    for beat, root in enumerate([48,55,60,64,62,59,55,50,53,57,60,65,64,62,55,48]):
        t = beat*225000
        for c in range(chips):
            put(t,c,7,56)
            for ch,offset in enumerate([0,7,12]):
                note = root+offset+[0,12,-12,19][c]
                period = round(1022727*(chips//2)/(16*440*2**((note-69)/12)))
                put(t,c,2*ch,period&255)
                put(t,c,2*ch+1,period>>8)
                put(t,c,8+ch, [15,11,12][ch] if beat >= c else 0)
        for c in range(chips):
            for ch in range(3):
                put(t+196000,c,8+ch,0)
    return "".join(rows).encode()


speech = b"""0 4 3 0x80
0 4 1 0x60
0 4 2 0x50
0 4 4 0xe6
0 4 0 0x41
0 4 3 0x2c
180000 4 0 0x49
360000 4 0 0x50
540000 4 0 0x41
720000 4 3 0x80
"""

if __name__ == "__main__":
    for name, data, chips in [("mockingboard", music(2), 2), ("phasor", music(4), 4),
                              ("phonemes", speech, 2)]:
        Path(name+".txt").write_bytes(data)
        print(name, render(data, name+".wav", chips, 180))
