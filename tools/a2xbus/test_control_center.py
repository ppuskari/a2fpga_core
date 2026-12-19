import copy
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import a2xbus_receiver as receiver
if os.name != "nt":
    import a2xbus_host_console as host


@unittest.skipIf(os.name=="nt","Debian curses supervisor")
class HostTests(unittest.TestCase):
    def test_config(self):
        c=copy.deepcopy(host.DEFAULTS)
        cmds=host.commands(c)
        self.assertIn("--capture",cmds["Radio/Capture"])
        self.assertIn("192.168.5.235:192.168.7.72",cmds["Publisher"])
        self.assertNotIn("--isolated-egress",cmds["Radio/Capture"])
        c["live_directory"]=["radio-browser"]
        with self.assertRaises(ValueError):host.commands(c)
        c["isolated_egress"]=True
        self.assertIn("--isolated-egress",host.commands(c)["Radio/Capture"])
        c["publish_port"]=c["port"]
        with self.assertRaises(ValueError):host.commands(c)
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"host.json"
            host.save_config(p,host.DEFAULTS)
            self.assertEqual(host.load_config(p),host.DEFAULTS)

    def test_service_lifecycle(self):
        s=host.Service("test")
        s.start([sys.executable,"-u","-c","import time; print('AXA6 LISTEN test', flush=True); time.sleep(30)"])
        try:
            deadline=time.monotonic()+5
            while s.state()!="LISTENING" and time.monotonic()<deadline:time.sleep(.03)
            self.assertEqual(s.state(),"LISTENING")
            pid=s.proc.pid
            s.start([sys.executable,"-c","raise SystemExit(1)"])
            self.assertEqual(s.proc.pid,pid)
            s.stop()
            deadline=time.monotonic()+4
            while s.state()=="STOPPING" and time.monotonic()<deadline:s.tick();time.sleep(.03)
            self.assertIsNotNone(s.proc.poll())
            self.assertTrue(s.state().startswith("EXIT "))
        finally:
            if s.proc and s.proc.poll() is None:s.proc.kill();s.proc.wait()


class ReceiverTests(unittest.TestCase):
    def test_reconnect_and_pcm(self):
        stop=threading.Event();events=[];blocks=[];attempts=[]
        class Out:
            def __init__(self,**kwargs):
                self.args=kwargs
                assert kwargs["samplerate"]==44100 and kwargs["channels"]==2
                assert kwargs["device"]==3
            def __enter__(self):return self
            def __exit__(self,*args):pass
            def write(self,b):blocks.append(b);return len(blocks)==1
        def subscribe(*args):
            attempts.append(1)
            if len(attempts)==1:raise EOFError("No active source")
            yield b"x"*1024
            yield b"y"*1024
        with patch.object(stop,"wait",return_value=False):
            receiver.receive("localhost","127.0.0.1",48725,3,stop,lambda *e:events.append(e),subscribe,Out)
        self.assertEqual(blocks,[b"x"*1024,b"y"*1024])
        self.assertEqual(len(attempts),2)
        self.assertIn(("stats","Blocks 2 | Audio underflows 1 | Reconnects 1"),events)
        self.assertEqual(events[-1],("ended",None))

    def test_malformed_frame_no_retry(self):
        attempts=[];events=[]
        def subscribe(*args):
            attempts.append(1)
            raise ValueError("CRC")
            yield
        receiver.receive("localhost","127.0.0.1",48725,None,threading.Event(),lambda *e:events.append(e),subscribe,lambda **kw:None)
        self.assertEqual(len(attempts),1)
        self.assertTrue(any("CRC" in str(e) for e in events))
        self.assertEqual(events[-1],("ended",None))

    def test_native_command(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"GS receiver.py";p.write_text("print('test')")
            argv=receiver.gs_command(str(p),'["--port","1234","arg with space"]')
            self.assertEqual(argv,[sys.executable,"-u",str(p.resolve()),"--port","1234","arg with space"])
            for invalid in ("not JSON",'{"x":1}',"[123]"):
                with self.assertRaises(ValueError):receiver.gs_command(str(p),invalid)


if __name__=="__main__":unittest.main()
