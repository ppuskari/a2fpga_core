"""R9B12/R9B12L independent address and CDC models. No hardware timing claims."""
from pathlib import Path
from itertools import permutations
import unittest
ROOT = Path(__file__).resolve().parents[2]
def gray(n):
    return n ^ (n >> 1)

class Checks(unittest.TestCase):
    def test_gray(self):
        glitches = 0
        for a in range(16):
            b = (a+1) % 16
            self.assertEqual((gray(a)^gray(b)).bit_count(), 1)
            for order in permutations([k for k in range(4) if (a^b) >> k & 1]):
                interim = a
                for bit in order:
                    interim ^= 1 << bit
                    glitches += gray(interim) not in (gray(a), gray(b))
                self.assertEqual(interim,b)
        self.assertGreater(glitches,0)
        self.assertNotIn(gray(0), (gray(7),gray(8)))
        source = (ROOT/'hdl/sdram/mem_port_cdc.sv').read_text(encoding='utf8')
        self.assertIn('wr_ptr_gray <= wr_bin_next ^ (wr_bin_next >> 1);',source)
        self.assertIn('wr_gray_sync1 <= wr_ptr_gray;',source)

    def test_fifo(self):
        # Time units: 10 per SDRAM and 20 per logic cycle. Includes coincident edges.
        for phase in range(20):
            for burst in (1,2):
                ram=[None]*8
                sent=got=s1=s2=wgray=0
                for t in range(0,40100):
                    if t % 20 == phase:
                        if s2 != gray(got % 16):
                            self.assertLess(got,sent)
                            self.assertEqual(ram[got % 8],got)
                            got+=1
                        s1,s2=wgray,s1
                    if t<40000 and t % 10==0 and t//10 % 8 < burst:
                        self.assertLess(sent-got,8)
                        ram[sent%8]=sent
                        sent+=1
                        wgray=gray(sent%16)
                self.assertEqual(sent,500*burst)
                self.assertEqual(sent,got)

    def test_offsets(self):
        for width,height in ((560,192),(640,200),(640,216)):
            stride=width//2
            base=words=0
            for y in range(1400):
                for x in range(stride):
                    off=base+x
                    if y<height:
                        self.assertEqual(off, y*stride+x)
                        self.assertLess(off,1<<17)
                    if off < 1<<17:
                        self.assertEqual(off,words)
                        self.assertLess(0x1c0000+off,0x1e0000)
                        words+=1
                if base < 1<<17:
                    base+=stride
            self.assertEqual(words,1<<17)
        self.assertEqual((0x1c0000+0x40000)&0x1fffff,0)
        self.assertEqual((0x1c0000+0x50000)&0x1fffff,0x10000)

if __name__=='__main__':
    unittest.main()
