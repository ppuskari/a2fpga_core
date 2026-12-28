"""Independent behavioral check of the R4A background-link qualification and delay."""
def classify(legacy, samples):
    matched = 0
    unmatched = foreground = False
    _, last_fg, last_bg = samples[0]
    for border, fg, bg in samples[1:]:
        if fg != last_fg:
            foreground = True
        if bg != last_bg:
            if bg == border:
                matched += 1
            else:
                unmatched = True
        last_fg, last_bg = fg, bg
    return legacy and matched >= 2 and not unmatched and not foreground

def trace(palette, match=True):
    border=0; fg=15; bg=0
    out=[(border,fg,bg)]
    for border in (1,15,2,0):
        out.append((border,fg,bg))  # C034 first, then C022
        if palette=='background': bg=border if match else (border^4)
        elif palette=='foreground': fg=border if border else 15
        out.append((border,fg,bg))
    return out

assert classify(True,trace('background'))
assert not classify(True,trace('foreground'))
assert not classify(True,trace('background',False))
assert not classify(True,trace('none'))
assert not classify(False,trace('background'))
assert not classify(True,[(0,15,0),(1,15,0),(1,15,1)])
assert not classify(True,trace('background')+[(0,1,0)])
print('PASS: only matched multi-transition legacy background frames qualify; foreground, mixed, static, independent and SHR frames unchanged.')

def target(y, shift):
    row=y//2
    return None if shift and row<3 else row-(3 if shift else 0)

for y in range(480):
    assert target(y,False)==y//2
    assert target(y,True)==(None if y<6 else (y-6)//2)
    if y%2: assert target(y,True)==target(y-1,True)
# Four native scanline color bands, each eight HDMI rows. Compare transition positions.
for start in (0,4,24,100,192,232):
    actual=[y for y in range(480) if target(y,True) is not None and start<=target(y,True)<start+4]
    expected=list(range((start+3)*2,min(480,(start+7)*2)))
    assert actual==expected
assert target(479,True)==236  # bottom is clipped, never wraps into top
print('PASS: three-native-row / six-HDMI-row delay, paired scanlines, top prefix and bottom clipping; no wrap.')
print('Reference model only; FPGA phase correction requires physical validation.')
