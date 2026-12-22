import unittest
import struct
from a2xbus_audiofx_control import process,validate,State

class TestChain(unittest.TestCase):
    def test_bypass(self):
        b=struct.pack('<2h',-32768,123)
        self.assertEqual(process(b,{'bypass':True,'stages':[]})[0],b)
    def test_gain(self):
        b=struct.pack('<2h',10000,-20000)
        c=validate({'bypass':False,'stages':[{'kind':'gain','db':-6,'enabled':True}]})
        self.assertEqual(struct.unpack('<2h',process(b,c)[0]),(5012,-10024))
    def test_invalid(self):
        with self.assertRaises(ValueError):validate({'bypass':False,'stages':[{'kind':'gain','db':99,'enabled':True}]})
    def test_atomic(self):
        s=State({'bypass':False,'stages':[]})
        s.configure({'bypass':True,'stages':[]})
        self.assertTrue(s.status()['config']['bypass'])
