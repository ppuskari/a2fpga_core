"""A5R1 gateway timing counters; no network/audio dependencies."""
import unittest
from unittest.mock import Mock,patch
from types import SimpleNamespace
from contextlib import redirect_stdout
from io import StringIO
from a2xbus_radio import DeliveryTiming,PcmPacer,radio_open_mode,serve_client,packet,OPEN,OPEN_PACED,BLOCK,PCM_BYTES_PER_SECOND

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


class Pacing(unittest.TestCase):
    def test_bounded_startup_and_independent_sessions(self):
        now=[0.]
        def sleep(dt):now[0]+=dt
        a=PcmPacer(burst=256,clock=lambda:now[0],sleep=sleep)
        b=PcmPacer(burst=256,clock=lambda:now[0],sleep=sleep)
        for _ in range(256):a.wait()
        self.assertEqual(now[0],0.)
        # A backlog equivalent to 30 seconds must not rush out in 6 seconds.
        for _ in range(5217-256):a.wait()
        expected=(5217-256)*BLOCK/PCM_BYTES_PER_SECOND
        self.assertAlmostEqual(now[0],expected,places=5)
        # b has its own bucket; a cannot deplete b.
        before=now[0]
        for _ in range(256):b.wait()
        self.assertEqual(now[0],before)
        # A decoder stall cannot accumulate unlimited catch-up credit.
        now[0]+=30
        before=now[0]
        for _ in range(256):a.wait()
        self.assertEqual(now[0],before)
        a.wait();self.assertAlmostEqual(now[0]-before,BLOCK/PCM_BYTES_PER_SECOND,places=5)

    def test_legacy_and_paced_open(self):
        self.assertFalse(radio_open_mode(packet(OPEN,1,flags=0)))
        self.assertTrue(radio_open_mode(packet(OPEN,1,flags=OPEN_PACED)))
        with self.assertRaises(ValueError):radio_open_mode(packet(OPEN,1,flags=1))

    def test_send_timeout_diagnostics_and_legacy_timeout(self):
        for flag in (0,OPEN_PACED):
            with self.subTest(flag=flag):
                conn=Mock()
                conn.recv.return_value=packet(OPEN,1,flags=flag)
                conn.sendall.side_effect=[None,TimeoutError("timed out")]
                proc=Mock()
                proc.stdout=Mock()
                args=SimpleNamespace(tone=True,gain=1,timing=True)
                log=StringIO()
                with patch("a2xbus_radio.subprocess.Popen",return_value=proc),patch("a2xbus_radio.read_pcm",return_value=b"x"*BLOCK),redirect_stdout(log):
                    with self.assertRaises(TimeoutError):serve_client(conn,"peer",args)
                self.assertIn("AXR SEND peer SEQ=2",log.getvalue())
                self.assertNotIn("AXR DECODER",log.getvalue())
                self.assertEqual(conn.settimeout.call_args_list[-1].args[0],15 if flag else 5)
                proc.terminate.assert_called_once()

if __name__=="__main__":unittest.main()
