"""Picker-only Apple II Plus arrow aliases. No player, cache or firmware changes.

The original Universal disk and old standalone MOD input are hash-pinned by
patch_native.py. In-place edits preserve every loader and data address.
Left ($08) is identical to Ctrl-H, so B is the explicit parent-folder key.
"""
import re
from py65.devices.mpu6502 import MPU

BASE = 0x2000

def rel(pc, target):
    delta = target - (pc + 2)
    assert -128 <= delta <= 127, (hex(pc), hex(target))
    return delta & 255

def word(buf, address):
    i = address - BASE
    return buf[i] | (buf[i+1] << 8)

def exercise(buf, start, targets):
    # Execute real picker dispatch code until a navigation handler is reached.
    # All handlers are unmodified; neither the keyboard reader nor UI text
    # input routines are redirected.
    for key, target in targets.items():
        mem = [0] * 65536
        mem[BASE:BASE+len(buf)] = buf
        m = MPU(memory=mem)
        m.pc = start
        m.a = key
        m.sp = 0xff
        for _ in range(100):
            if m.pc == target:
                break
            m.step()
        else:
            raise AssertionError((hex(key), hex(target), hex(m.pc)))
        assert m.sp == 0xff

def rewrite(buf, site, up, down, quit_jump, quit_target, parent, start, enter, up_final, down_final):
    i = site - BASE
    old = (bytes.fromhex("c908d0034c") + parent.to_bytes(2,"little") +
           bytes.fromhex("29dfc951d0034c") + quit_target.to_bytes(2,"little"))
    assert len(old) == 16 and buf[i:i+16] == old
    # Use short branches to the already existing Ctrl-J, Ctrl-K and Esc
    # handlers. Keep alphabetic normalization and preserve Q/q, B/b, U/D.
    new = bytes([0xc9,0x08,0xf0,rel(site+2,up),
                 0xc9,0x15,0xf0,rel(site+6,down),
                 0x29,0xdf,0xc9,0x51,0xf0,rel(site+12,quit_jump),
                 0xea,0xea])
    assert len(new) == len(old)
    buf[i:i+16] = new
    exercise(buf,start,{0x08:up_final,0x0b:up_final,0x55:up_final,0x75:up_final,
                        0x15:down_final,0x0a:down_final,0x44:down_final,0x64:down_final,
                        0x42:parent,0x62:parent,0x51:quit_target,0x71:quit_target,
                        0x1b:quit_target,0x0d:enter})

def patch_ntp_arrows(name, buf):
    quit_target = 0x29b4 if name == "NTPDIAG.SYSTEM" else 0x2922
    assert buf[0x6a37-BASE:0x6a3e-BASE] == bytes.fromhex("c90dd0034c846b")
    assert buf[0x6a42-BASE:0x6a4d-BASE] == bytes([0x4c,quit_target&255,quit_target>>8,0xc9,0x0a,0xf0,0x43,0xc9,0x0b,0xf0,0x53])
    rewrite(buf,0x6a4d,0x6aa0,0x6a8c,0x6a42,quit_target,0x6af4,0x6a37,0x6b84,0x6aa0,0x6a8c)
    print("PASS picker arrow aliases and preserved native keys",name)

def patch_mod_arrows(name, original):
    buf = bytearray(original)
    # Both pinned MOD forms share the source-level picker dispatch, but
    # their link addresses differ. Locate exactly one complete opcode
    # signature; read the original absolute targets, never guess them.
    pat = re.compile(rb"\xc9\x0a\xd0\x03\x4c(..)\xc9\x0b\xd0\x03\x4c(..)\xc9\x08\xd0\x03\x4c(..)\x29\xdf\xc9\x51\xd0\x03\x4c(..)",re.S)
    matches=list(pat.finditer(buf))
    assert len(matches)==1, name
    match=matches[0]
    down,up,parent,quit_target=[int.from_bytes(v,"little") for v in match.groups()]
    begin=BASE+match.start()
    site=begin+14
    start=begin-14
    assert buf[start-BASE:start-BASE+5]==bytes.fromhex("c91bd0034c")
    assert word(buf,start+5)==quit_target
    assert buf[start+7-BASE:start+12-BASE]==bytes.fromhex("c90dd0034c")
    enter=word(buf,start+12)
    rewrite(buf,site,begin+11,begin+4,start+4,quit_target,parent,start,enter,up,down)
    for old,new in (
        (b"UP/DOWN or U/D: select",b"ARROWS or U/D: select "),
        (b"U/D SELECT  RETURN PLAY/ENTER  J JUKE",b"ARROWS/U/D RETURN PLAY/OPEN  J JUKE"),
    ):
        assert len(new)<=len(old)
        if old in buf:
            assert buf.count(old)==1
            pos=buf.index(old)
            buf[pos:pos+len(old)]=new.ljust(len(old),b" ")
    print("PASS picker arrow aliases and preserved native keys",name)
    return bytes(buf)
