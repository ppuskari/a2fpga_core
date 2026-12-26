import struct
import unittest
from a2xbus_audiofx import process

class AudioFXTests(unittest.TestCase):
    def test_unity(self):
        b = struct.pack('<4h', -32768, 32767, 0, 123)
        self.assertEqual(process(b), (b, 32768, 32768))
    def test_attenuation(self):
        b = struct.pack('<2h', 10000, -10000)
        out, pin, pout = process(b, -6.020599913279624)
        self.assertEqual(struct.unpack('<2h', out), (5000, -5000))
        self.assertEqual((pin,pout), (10000,5000))
    def test_clip(self):
        out, _, peak = process(struct.pack('<2h', 30000,-30000), 6)
        self.assertEqual(struct.unpack('<2h', out), (32767,-32768))
        self.assertEqual(peak,32768)
    def test_invalid(self):
        for b,g in [(b'',0),(b'123',0),(b'1234',float('nan')),(b'1234',25)]:
            with self.assertRaises(ValueError): process(b,g)

if __name__ == '__main__': unittest.main()
