"""A5R1 gateway timing counters; no network/audio dependencies."""
import unittest
from a2xbus_radio import DeliveryTiming

class Timing(unittest.TestCase):
    def test_read_vs_send_and_throttle(self):
        lines=[]
        m=DeliveryTiming("192.168.7.72","radio",clock=lambda:0,emit=lines.append)
        m.record(2,1_000_000,2_000_000,3_000_000)
        m.record(3,60_000_000,1_000_000,64_000_000)
        m.record(4,100_000,50_000_000,114_100_000)
        self.assertEqual(m.late,2)
        self.assertEqual(m.max_read,60_000_000)
        self.assertEqual(m.max_send,50_000_000)
        self.assertEqual(m.max_gap,61_000_000)
        self.assertEqual(len(lines),1)
        self.assertIn("SEQ=3 GAP=61000 READ=60000 SEND=1000",lines[0])
        m.report(115_000_000)
        self.assertIn("BLK=3 G35=2 GAPMAX=61000 READMAX=60000 SENDMAX=50000",lines[1])
        self.assertEqual(m.blocks,0)
        m.report(116_000_000)
        self.assertEqual(len(lines),2)
    def test_periodic_report_keeps_gap_boundary(self):
        lines=[]
        m=DeliveryTiming("sink","capture",clock=lambda:0,emit=lines.append)
        m.record(2,0,0,29_990_000_000)
        m.record(3,0,0,30_000_000_000)
        self.assertIn("BLK=2 G35=0",lines[-1])
        self.assertEqual(m.blocks,0)
        m.record(4,1_000_000,2_000_000,30_040_000_000)
        self.assertEqual(m.max_gap,40_000_000)
        self.assertEqual(m.late,1)

if __name__=="__main__":unittest.main()
