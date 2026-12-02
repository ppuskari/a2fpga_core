#!/usr/bin/env python3
"""Build DOC A2I2 banks from WAV/FLAC samples. Requires numpy/scipy/soundfile.

Each zone is a single DOC wavetable, either one-shot or a prepared full-table
loop. PCM gain is baked into the wave, preserving the established FPGA gain.
The Salamander preset is a 12-zone, 64 KiB one-shot attack/decay instrument,
not a reproduction of the original multi-gigabyte piano.
"""
import argparse
import json
import math
import pathlib
import struct
import urllib.parse
import urllib.request
import zlib

AY_HZ = 1022727.0
DOC_FRAME = 7159090.0 / 80.0
HEADER = struct.Struct("<4sIII")
TABLE_BYTES = 128
SAMPLE_MAX = 65536
SALAMANDER_URL = "https://raw.githubusercontent.com/sfzinstruments/SalamanderGrandPiano/master/Samples/"
CREDITS = """Salamander Grand Piano V3, Alexander Holm (Yamaha C5).
Source: https://github.com/sfzinstruments/SalamanderGrandPiano
License: Creative Commons Attribution 3.0 Unported
https://creativecommons.org/licenses/by/3.0/
Modified for A2FPGA: velocity layer 8, selected roots, mono conversion,
band-limited resampling, onset trimming, gain normalization, truncation,
end fade, 8-bit offset-binary quantization and DOC zone/pitch mapping.
"""

# (root name, MIDI, sample size, sampling rate)
PRESET = [
    ("A0",21,4096,8000), ("C1",24,4096,8000),
    ("C2",36,4096,10000), ("C3",48,4096,12000),
    ("F#3",54,4096,14000), ("C4",60,4096,16000),
    ("F#4",66,8192,22050), ("C5",72,8192,22050),
    ("F#5",78,8192,22050), ("C6",84,8192,22050),
    ("F#6",90,4096,24000), ("C7",96,4096,24000),
]

def hz(midi):
    return 440.0 * 2.0 ** ((float(midi)-69.0)/12.0)

def descriptor(limit, address, size, res, k, one_shot):
    wts = int(math.log2(size))-8
    return struct.pack("<HBB", limit, address>>8, (wts<<3)|res) + k.to_bytes(3,"little") + bytes([int(one_shot)])

def validate(payload):
    if len(payload) <= TABLE_BYTES or len(payload)>TABLE_BYTES+SAMPLE_MAX:
        raise ValueError("payload size")
    waves=payload[TABLE_BYTES:]
    if len(waves)%256 or 0 in waves:
        raise ValueError("PCM must be 256-byte aligned and nonzero")
    prev=0
    last=None
    for i in range(16):
        d=payload[i*8:i*8+8]
        limit,wtp,rts=struct.unpack("<HBB",d[:4])
        k=int.from_bytes(d[4:7],"little")
        size=256<<((rts>>3)&7)
        addr=wtp<<8
        low=prev+1 if prev else 2
        if not max(2,prev)<=limit<=4095 or rts&0xc0 or addr%size or addr+size>len(waves) or d[7]>2 or not k or k//limit==0:
            raise ValueError(f"invalid descriptor {i}")
        if limit==prev:
            if d!=last: raise ValueError("duplicate bound must repeat descriptor")
        elif k//low>65535:
            raise ValueError("frequency overflow")
        prev,last=limit,d
    if prev!=4095: raise ValueError("zone table does not cover all periods")
    return payload

def encode(zones, ay_hz=AY_HZ, doc_frame=DOC_FRAME):
    """Zones: dicts with midi or root_hz, rate, size, pcm, one_shot."""
    if not 1<=len(zones)<=16:
        raise ValueError("1 to 16 zones required")
    if not math.isfinite(ay_hz) or not math.isfinite(doc_frame) or min(ay_hz,doc_frame)<=0:
        raise ValueError("clock values must be finite and positive")
    zones=[dict(z) for z in zones]
    for z in zones:
        z["root"]=float(z.get("root_hz",hz(z.get("midi",69))))
        if not math.isfinite(z["root"]) or z["root"]<=0 or z["rate"]<=0:
            raise ValueError("invalid root or sample rate")
        if z["size"] not in [256<<i for i in range(8)] or len(z["pcm"])!=z["size"] or 0 in z["pcm"]:
            raise ValueError("invalid DOC waveform")
    # Allocate largest first: all blocks naturally aligned, no fragmentation.
    image=bytearray()
    for z in sorted(zones,key=lambda z:-z["size"]):
        z["address"]=len(image)
        image.extend(z["pcm"])
    if len(image)>SAMPLE_MAX:
        raise ValueError("waveforms exceed 64 KiB")
    zones.sort(key=lambda z:-z["root"])
    if any(a["root"]<=b["root"] for a,b in zip(zones,zones[1:])):
        raise ValueError("root frequencies must be unique")
    table=[]
    prev=0
    for i,z in enumerate(zones):
        root=z["root"]
        limit=4095 if i==len(zones)-1 else int((ay_hz/16)/math.sqrt(root*zones[i+1]["root"]))
        if limit<=prev or not 2<=limit<=4095:
            raise ValueError("roots produce empty AY period zone")
        low=prev+1 if prev else 2
        wts=int(math.log2(z["size"]))-8
        for res in range(7,-1,-1):
            k=round(z["rate"]*2**(9+res-wts)*(ay_hz/16)/(doc_frame*root))
            if 0<k<=0xffffff and k//low<=65535 and k//limit>0: break
        else:
            raise ValueError(f"cannot calibrate zone {root:.2f} Hz")
        table.append(descriptor(limit,z["address"],z["size"],res,k,z["one_shot"]))
        print(f"{root:8.2f} Hz  P {low:4d}-{limit:4d}  0x{z['address']:04X}  {z['size']:5d} B  {z['rate']:5d} Hz  RES {res}  K {k}")
        prev=limit
    table.extend([table[-1]]*(16-len(table)))
    payload=validate(b"".join(table)+image)
    return HEADER.pack(b"A2I2",len(payload),zlib.crc32(payload),2)+payload

def convert(path, rate, size, one_shot, gain=0.80, start_sec=None):
    import numpy as np
    import soundfile as sf
    from scipy.signal import resample_poly
    if not 0<gain<=1: raise ValueError("gain must be >0 and <=1")
    x,sr=sf.read(str(path),dtype="float64",always_2d=True)
    x=x.mean(axis=1)
    if not len(x) or not np.all(np.isfinite(x)) or not np.max(np.abs(x)):
        raise ValueError(f"empty/silent/invalid sample: {path}")
    if start_sec is not None:
        if not 0<=start_sec<len(x)/sr: raise ValueError("invalid start_sec")
        x=x[round(start_sec*sr):]
    elif one_shot:
        # Retain a short pre-roll before a detectable hammer onset.
        hits=np.flatnonzero(np.abs(x)>=np.max(np.abs(x))*0.003)
        if len(hits): x=x[max(0,int(hits[0])-round(sr*0.002)):]
    g=math.gcd(int(rate),int(sr))
    x=resample_poly(x,int(rate)//g,int(sr)//g)
    if len(x)<size and not one_shot:
        raise ValueError("prepared loop shorter than requested table")
    x=np.pad(x[:size],(0,max(0,size-len(x))))
    if one_shot:
        # Remove abrupt truncation, without fading the hammer attack.
        tail=min(size//4,max(1,round(rate*0.025)))
        x[-tail:]*=np.linspace(1,0,tail)
    peak=float(np.max(np.abs(x)))
    if not peak: raise ValueError("silent converted sample")
    pcm=np.clip(np.rint(x*(127*gain/peak)),-127,127).astype(np.int16)+128
    return pcm.astype(np.uint8).tobytes()

def convert_sustain(path, rate, size, root, gain=0.80):
    """Attack once, repeat the second half. Match nominal root phase over
    the loop length, then crossfade into the samples preceding the loop
    start. Preserve a single gain normalization over attack and sustain."""
    import numpy as np
    import soundfile as sf
    from scipy.signal import resample_poly
    if not 0 < gain <= 1:
        raise ValueError("gain must be >0 and <=1")
    half = size // 2
    cycles = max(1, round(half * root / rate))
    rate = round(half * root / cycles)
    x, sr = sf.read(str(path), dtype="float64", always_2d=True)
    x = x.mean(axis=1)
    if not len(x) or not np.all(np.isfinite(x)) or not np.max(np.abs(x)):
        raise ValueError(f"empty/silent/invalid sample: {path}")
    hits = np.flatnonzero(np.abs(x) >= np.max(np.abs(x)) * 0.003)
    if len(hits):
        x = x[max(0, int(hits[0]) - round(sr * 0.002)):]
    g = math.gcd(rate, sr)
    x = resample_poly(x, rate // g, sr // g)
    if len(x) < size:
        raise ValueError(f"recording too short for sustained table: {path}")
    x = x[:size].copy()
    # Blend into the waveform immediately preceding the loop entrance.
    # Nominal fundamental phase matches over the half-table duration.
    # A raised-cosine crossfade reduces discontinuities in other partials.
    fade = min(half // 4, max(8, round(rate * .025)))
    w = .5 - .5 * np.cos(np.linspace(0, np.pi, fade))
    x[-fade:] = x[-fade:] * (1-w) + x[half-fade:half] * w
    peak = float(np.max(np.abs(x)))
    if not peak:
        raise ValueError(f"silent converted sample: {path}")
    pcm = np.clip(np.rint(x * (127 * gain / peak)), -127, 127).astype(np.int16) + 128
    return pcm.astype(np.uint8).tobytes(), rate

def stable_sustain_wave(x, rate, half, cycles):
    """Retain the recorded hammer and fit a stationary harmonic tail.

    The sustain half contains an exact integer number of fundamental
    cycles; no repeating amplitude envelope or detuned beat pattern.
    Fit complex harmonic coefficients near the attack/sustain boundary
    using a Hann window, then phase-continuously blend the recorded
    attack into this waveform. No independent normalization of the tail.
    """
    import numpy as np
    x = np.asarray(x, dtype=np.float64)
    if half < 16 or cycles < 1 or len(x) < 2*half:
        raise ValueError("insufficient stable sustain source")
    if not np.all(np.isfinite(x)):
        raise ValueError("invalid sustain source")
    f = cycles / half  # cycles/sample, exact loop period
    # Analyze a local window around the transition rather than recirculating
    # the entire changing recording. Keep all useful harmonic phases.
    span = min(half, max(32, round(8/f), round(rate*.075)))
    start = half - span//2
    stop = start + span
    n = np.arange(start, stop, dtype=np.float64)
    w = np.hanning(span)
    local = x[start:stop].copy()
    local -= np.average(local, weights=w)
    nh = min(64, int(.45/f))
    if nh < 1:
        raise ValueError("fundamental above supported sample bandwidth")
    # Weighted Fourier projection at exact integer loop bins.
    k = np.arange(1, nh+1, dtype=np.float64)
    basis = np.exp(2j*np.pi*f*k[:,None]*n[None,:])
    coeff = 2 * (basis.conj() @ (local*w)) / w.sum()
    # Synthesize a phase-continuous extension, including the overlap with
    # the original attack. Use integer-bin phase in the loop itself.
    fade = min(half//3, max(16, round(rate*.030), round(2/f)))
    t = np.arange(half-fade, 2*half, dtype=np.float64)
    synth = np.real(coeff @ np.exp(2j*np.pi*f*k[:,None]*t[None,:]))
    # Match the fitted sustain to the recorded local RMS. Never amplify
    # a weak/noisy fit by more than 2x; allow a gentle drop into sustain.
    rms_src = np.sqrt(np.average(local**2, weights=w))
    rms_fit = np.sqrt(np.mean(synth[fade:]**2))
    if rms_fit <= max(1e-12, rms_src*.05):
        raise ValueError("stable harmonic fit too weak; inspect source pitch")
    synth *= min(2.0, .85*rms_src/rms_fit)
    blend = .5 - .5*np.cos(np.linspace(0, np.pi, fade))
    attack = x[:half].copy()
    attack[-fade:] = attack[-fade:]*(1-blend) + synth[:fade]*blend
    return np.concatenate((attack, synth[fade:]))

def convert_stable_sustain(path, rate, size, root, gain=.80):
    import numpy as np
    import soundfile as sf
    from scipy.signal import resample_poly
    if not 0 < gain <= 1:
        raise ValueError("gain must be >0 and <=1")
    half = size//2
    cycles = max(1, round(half*root/rate))
    rate = round(half*root/cycles)
    x, sr = sf.read(str(path), dtype="float64", always_2d=True)
    x = x.mean(axis=1)
    if not len(x) or not np.all(np.isfinite(x)) or not np.max(np.abs(x)):
        raise ValueError(f"empty/silent/invalid sample: {path}")
    hits = np.flatnonzero(np.abs(x) >= np.max(np.abs(x))*.003)
    if len(hits):
        x = x[max(0, int(hits[0])-round(sr*.002)):]
    g = math.gcd(rate, sr)
    x = resample_poly(x, rate//g, sr//g)
    if len(x) < size:
        raise ValueError(f"recording too short for sustained table: {path}")
    y = stable_sustain_wave(x[:size], rate, half, cycles)
    # Retain the old attack-based normalization, not a separate loud loop.
    peak = max(float(np.max(np.abs(x[:size]))), float(np.max(np.abs(y))))
    pcm = np.clip(np.rint(y*(127*gain/peak)), -127, 127).astype(np.int16)+128
    return pcm.astype(np.uint8).tobytes(), rate

def stable_self_test():
    import numpy as np
    for name, midi, size, nominal in PRESET:
        half = size//2
        root = hz(midi)
        cycles = max(1, round(half*root/nominal))
        rate = round(half*root/cycles)
        f = cycles/half
        n = np.arange(size)
        # Decay plus two detuned components reproduces a beating input.
        x = (.7*np.sin(2*np.pi*f*n) +
             .22*np.sin(2*np.pi*f*1.004*n+.4) +
             .15*np.sin(4*np.pi*f*n+.7))*np.exp(-n/(rate*.45))
        y = stable_sustain_wave(x, rate, half, cycles)
        assert len(y) == size and np.all(np.isfinite(y))
        assert np.array_equal(y[:half//2], x[:half//2])
        spec = np.abs(np.fft.rfft(y[half:]))
        bins = np.arange(len(spec))
        off = (bins % cycles != 0)
        assert np.max(spec[off], initial=0) < 1e-8*np.max(spec)
        assert np.sqrt(np.mean(y[half:]**2)) > 0
        pcm = np.clip(np.rint(y*100/max(np.max(np.abs(y)),1e-12)),
                      -127,127).astype(np.int16)+128
        assert 0 not in pcm
        print(f"{name}: {cycles} exact loop cycles, stationary harmonic tail")
    print("Stable sustain self-test passed (synthetic beating inputs)")

def locate(root, name, layer, download):
    # Original libraries may spell sharps either '#' or 's'.
    names=[name+f"v{layer}",name.replace("#","s")+f"v{layer}"]
    for stem in dict.fromkeys(names):
        for suffix in (".flac",".wav"):
            found=next(root.rglob(stem+suffix),None)
            if found: return found
    if download:
        root.mkdir(parents=True,exist_ok=True)
        for stem in dict.fromkeys(names):
            dst=root/(stem+".flac")
            try:
                with urllib.request.urlopen(SALAMANDER_URL+urllib.parse.quote(dst.name),timeout=90) as f:
                    data=f.read()
                if not data.startswith(b"fLaC"):
                    raise ValueError("download is not FLAC (possibly an LFS pointer)")
                dst.write_bytes(data)
                return dst
            except (OSError,ValueError) as e:
                print(f"{dst.name}: {e}")
    raise FileNotFoundError(f"missing sample {names[0]} in {root}; extract original library or use --download")

def self_test():
    # No audio libraries or Internet required for structural tests.
    zs=[dict(midi=m,rate=r,size=s,pcm=bytes([128])*s,one_shot=True)
        for _,m,s,r in PRESET]
    result=encode(zs)
    assert len(result)==16+128+65536
    magic,n,crc,layout=HEADER.unpack_from(result)
    assert (magic,n,layout)==(b"A2I2",len(result)-16,2)
    assert zlib.crc32(result[16:])==crc
    validate(result[16:])
    for pos in (1,3,7,128):
        bad=bytearray(result[16:])
        bad[pos]=0xff if pos<128 else 0
        try: validate(bad)
        except ValueError: pass
        else: raise AssertionError(f"invalid payload accepted at {pos}")
    for z in zs: z["one_shot"] = 2
    loop_result = encode(zs)
    assert len(loop_result) == len(result)
    assert all(loop_result[16 + 8*i + 7] == 2 for i in range(16))
    validate(loop_result[16:])
    print("A2I2 structural self-test passed (synthetic PCM, not audio or RTL simulation)")

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("output",type=pathlib.Path,nargs="?")
    group=p.add_mutually_exclusive_group()
    group.add_argument("--salamander",type=pathlib.Path)
    group.add_argument("--manifest",type=pathlib.Path)
    group.add_argument("--diagnostic",action="store_true",help="synthetic decaying sine test bank; no downloads or audio libraries")
    p.add_argument("--sustain",action="store_true",help="Salamander attack + private half-table sustain loop; requires capability 3 FPGA/MCU")
    p.add_argument("--stable-sustain",action="store_true",help="Pitch-locked harmonic sustain, same flag 2 FPGA format")
    p.add_argument("--stable-self-test",action="store_true",help="Run synthetic audio loop tests (numpy required)")
    p.add_argument("--download",action="store_true",help="fetch only the selected original FLACs")
    p.add_argument("--layer",type=int,default=8,choices=range(1,17))
    p.add_argument("--gain",type=float,default=.8)
    p.add_argument("--ay-hz",type=float,default=AY_HZ)
    p.add_argument("--doc-frame",type=float,default=DOC_FRAME)
    p.add_argument("--self-test",action="store_true")
    a=p.parse_args()
    if a.self_test: self_test(); return
    if a.stable_self_test: stable_self_test(); return
    if a.stable_sustain: a.sustain = True
    if not a.output or not (a.salamander or a.manifest or a.diagnostic):
        p.error("output and --salamander, --manifest or --diagnostic required")
    if a.sustain and not a.salamander:
        p.error('--sustain requires --salamander')
    zones=[]
    if a.diagnostic:
        if not 0<a.gain<=1: p.error("gain must be >0 and <=1")
        for name,midi,size,rate in PRESET:
            root=hz(midi)
            pcm=bytes(128+round(127*a.gain*math.sin(2*math.pi*root*i/rate)*
                math.exp(-3*i/rate)*min(1,(size-1-i)/max(1,rate*.025)))
                for i in range(size))
            zones.append(dict(midi=midi,size=size,rate=rate,one_shot=True,pcm=pcm))
    elif a.salamander:
        for name,midi,size,rate in PRESET:
            zones.append(dict(file=locate(a.salamander,name,a.layer,a.download),midi=midi,size=size,rate=rate,one_shot=True,gain=a.gain))
    else:
        for z in json.loads(a.manifest.read_text(encoding="utf-8"))["zones"]:
            z=dict(z)
            z["file"]=a.manifest.parent/z["file"]
            z.setdefault("one_shot",True)
            z.setdefault("gain",a.gain)
            zones.append(z)
    if not a.diagnostic:
        for z in zones:
            if a.sustain:
                converter = convert_stable_sustain if a.stable_sustain else convert_sustain
                z["pcm"], z["rate"] = converter(z["file"],int(z["rate"]),int(z["size"]),hz(z["midi"]),z["gain"])
                z["one_shot"] = 2  # descriptor flag: attack then second-half loop
            else:
                z["pcm"]=convert(z["file"],int(z["rate"]),int(z["size"]),z["one_shot"],z["gain"],z.get("start_sec"))
    result=encode(zones,a.ay_hz,a.doc_frame)
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_bytes(result)
    if a.salamander:
        credits = CREDITS.replace("layer 8",f"layer {a.layer}")
        if a.stable_sustain: credits += "Stable sustain edition: recorded attack plus stationary harmonic fit and crossfade.\n"
        elif a.sustain: credits += "Sustain edition: phase-targeted resampling and half-table crossfade.\n"
        a.output.with_suffix(".license.txt").write_text(credits,encoding="utf-8")
    print(f"{a.output}: {len(result)} bytes, CRC32={zlib.crc32(result[16:]):08X}")

if __name__=="__main__":
    main()
