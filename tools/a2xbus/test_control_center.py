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
import a2radio_desktop as desktop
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

    def test_dual_homed_and_persisted_directories(self):
        c=copy.deepcopy(host.DEFAULTS)
        c["allow"].remove("192.168.7.61");c["route"].remove("192.168.7.61:192.168.7.72")
        c["subscribe"].remove("192.168.7.61:192.168.7.72")
        for _ in range(2):host.add_controller(c,"192.168.7.61")
        self.assertEqual(c["allow"].count("192.168.7.61"),1)
        self.assertIn("192.168.7.61:192.168.7.72",c["route"])
        self.assertIn("192.168.7.61:192.168.7.72",c["subscribe"])
        with self.assertRaises(ValueError):host.enable_live_directories(c)
        host.enable_live_directories(c,True)
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"host.json";host.save_config(p,c)
            loaded=host.load_config(p);self.assertEqual(loaded,c)
            argv=host.commands(loaded)["Radio/Capture"]
            self.assertIn("--isolated-egress",argv)
            self.assertEqual(argv.count("--live-directory"),2)
            self.assertIn("internet-radio",argv)
            self.assertIn("radio-browser",argv)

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


class DiscoveryTests(unittest.TestCase):
    def test_known_gateway_without_local_broadcast(self):
        item=dict(name="A2XBUS-01",pcm_port=48722,control_port=48723)
        with patch.object(desktop,"ResourceClient") as client,patch.object(desktop,"discover",return_value=[]):
            client.return_value.describe.return_value=item
            rows,_=desktop.discover_known_gateway("192.168.7.74")
            self.assertEqual(rows,[dict(item,host="192.168.7.74")])
            client.assert_called_once_with("192.168.7.74",48723,timeout=2)
    def test_closed_gateway_and_broadcast_error(self):
        with patch.object(desktop,"ResourceClient") as client,patch.object(desktop,"discover",side_effect=OSError("broadcast unavailable")):
            client.return_value.describe.side_effect=EOFError("client closed")
            rows,detail=desktop.discover_known_gateway("192.168.7.74")
            self.assertEqual(rows,[])
            self.assertIn("allowlist",detail)
            self.assertIn("broadcast unavailable",detail)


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


class RadioBufferTests(unittest.TestCase):
    def test_independent_streams_and_bounded_fifo(self):
        stop=threading.Event()
        gate=threading.Event()
        def slow(cancel):
            yield b"a"
            while not gate.wait(0.01):
                if cancel.is_set():return
            yield b"b"
        def burst(cancel):
            for i in range(15):yield bytes([i])
        with desktop.RadioBuffer(slow,stop,prefill=2,capacity=3) as a:
            with desktop.RadioBuffer(burst,stop,prefill=2,capacity=3) as b:
                result=[]
                while b.ready():
                    block=b.take()
                    if block is not None:result.append(block)
                self.assertEqual(result,[bytes([i]) for i in range(15)])
                self.assertLessEqual(b.high,3)
                self.assertEqual(a.delivered,0)
                gate.set()
                self.assertTrue(a.ready())
                self.assertEqual([a.take(),a.take()],[b"a",b"b"])
                self.assertFalse(a.ready())

    def test_decoder_failure_drains_available_pcm_then_surfaces_error(self):
        def source(cancel):
            yield b"first"
            yield b"second"
            raise EOFError("decoder ended")
        with desktop.RadioBuffer(source,threading.Event(),prefill=4,capacity=8) as buf:
            self.assertTrue(buf.ready())
            self.assertEqual(buf.take(),b"first")
            self.assertEqual(buf.take(),b"second")
            with self.assertRaisesRegex(EOFError,"decoder ended"):buf.ready()

    def test_cancel_before_prefill(self):
        stop=threading.Event()
        def source(cancel):
            if cancel.wait(2):return
            yield b"late"
        with desktop.RadioBuffer(source,stop,prefill=2,capacity=4) as buf:
            stop.set()
            self.assertFalse(buf.ready())
        self.assertFalse(buf.worker.is_alive())

    def test_fragmented_pcm_and_cancellation(self):
        import socket
        from a2xbus_radio import HEADER,FORMAT,OPEN,PCM,OPEN_PACED,packet,recv_exact
        a,b=socket.socketpair()
        stop=threading.Event();requests=[]
        def server():
            with b:
                requests.append(recv_exact(b,HEADER.size))
                b.sendall(packet(OPEN,1,FORMAT.pack(44100,2,16,1,0)))
                frame=packet(PCM,2,b"x"*1024)
                b.sendall(frame[:5])
                time.sleep(.35)
                b.sendall(frame[5:])
                stop.wait(3)
        t=threading.Thread(target=server,daemon=True);t.start()
        try:
            with patch("a2xbus_resource.socket.create_connection",return_value=a):
                client=desktop.ResourceClient("localhost")
                gen=client.pcm_blocks(stop=stop,idle_timeout=2,paced=True)
                try:
                    self.assertEqual(next(gen),b"x"*1024)
                    self.assertEqual(requests,[packet(OPEN,1,flags=OPEN_PACED)])
                    stop.set()
                    with self.assertRaises(StopIteration):next(gen)
                finally:gen.close()
        finally:
            stop.set();a.close();t.join(4)


if __name__=="__main__":unittest.main()
