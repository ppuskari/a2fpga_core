import unittest
import queue
import struct
from relay import offer,clear,transition,SILENCE,BLOCK

class RelayTests(unittest.TestCase):
    def test_bounded(self):
        q=queue.Queue(2)
        for x in range(4):offer(q,x)
        self.assertEqual([q.get(),q.get()],[2,3])
    def test_clear(self):
        q=queue.Queue(2);offer(q,1);clear(q)
        self.assertTrue(q.empty())
    def test_fades(self):
        b=struct.pack('<512h',*([16000,-16000]*256))
        x=transition(b,(0,0),True)
        self.assertEqual(len(x),BLOCK)
        self.assertEqual(x[-4:],b[-4:])
        y=transition(SILENCE,(16000,-16000),False)
        self.assertEqual(y[-4:],bytes(4))
        self.assertGreater(struct.unpack('<h',y[:2])[0],15000)
if __name__=='__main__':unittest.main()
