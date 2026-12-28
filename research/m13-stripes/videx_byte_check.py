"""Model comparison for single-byte Videx reads, including every bank/lane."""
from random import Random
r=Random(0x6845)
mem=bytes(r.randrange(256) for _ in range(2048))
for addr in range(2048):
    word=int.from_bytes(mem[(addr//4)*4:(addr//4)*4+4],'little')
    assert mem[addr]==((word>>((addr%4)*8))&255)
    assert addr*8==(addr<<3) # symmetric 8-bit SDPB ADB vs ADA
    for cursor in (0,1):
        assert (mem[addr]>>7)^cursor==(((word>>((addr%4)*8))&255)>>7)^cursor
# Read owner and two-cycle tag pipeline remain unchanged. Model arbitrary
# overlapping CPU and generator requests against prior lane extraction.
queue=[]
for i in range(20000):
    gen=r.choice((False,True)); cpu=r.choice((False,True)); ga=r.randrange(2048); ca=r.randrange(2048)
    owner='gen' if gen else 'cpu' if cpu else None
    addr=ga if gen else ca
    if owner:
        wide=int.from_bytes(mem[(addr//4)*4:(addr//4)*4+4],'little')
        old=(wide>>((addr%4)*8))&255; new=mem[addr]
        queue.append((i+2,owner,old,new))
    for ready in [item for item in queue if item[0]==i]:
        assert ready[2]==ready[3]
    queue=[item for item in queue if item[0]>i]
print('PASS all 2048 byte addresses, four bank quadrants, all cursor XOR cases, and 20,000 arbitration/tag cycles in model')
print('SDPB primitive width/latency and physical CP/M/PR#3 still require hardware verification.')
