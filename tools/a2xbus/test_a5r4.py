import unittest
from a2xbus_capture import QueueRate

class ServoTests(unittest.TestCase):
    def test_low_queue_fills_and_high_drains(self):
        q=QueueRate()
        for _ in range(50):q.update(10,0,True)
        self.assertEqual(q.ppm,168)
        for _ in range(50):q.update(45,0,True)
        self.assertEqual(q.ppm,-252)
    def test_stall_hold_and_disconnect(self):
        q=QueueRate()
        for _ in range(20):q.update(10,0,True)
        old=q.ppm
        for _ in range(4):self.assertEqual(q.update(48,12,True),old)
        self.assertEqual(q.update(48,12,True),old-20)
        self.assertEqual(q.update(0,0,False),0)
    def test_limit(self):
        q=QueueRate()
        for _ in range(50):q.update(-100,0,True)
        self.assertEqual(q.ppm,300)
if __name__=="__main__":unittest.main()
