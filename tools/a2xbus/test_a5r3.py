"""A5R3 capture silence and queue telemetry, without Windows audio hardware."""
import socket
import struct
import threading
import time
import unittest
from unittest.mock import patch
import a2xbus_capture as cap
import a2xbus_radio as pcm
import a2xbus_radio_gateway as gw
from test_capture import CONTROLLER,SINK,state,until,tcp_pair

A=struct.pack("<hh",12000,-8000)*256
B=struct.pack("<hh",-4000,16000)*256

class PersistentCapture(unittest.TestCase):
    def test_gain(self):
        self.assertEqual(cap.apply_gain(A,1),A)
        self.assertEqual(cap.apply_gain(A,0),cap.SILENCE)
        self.assertEqual(cap.apply_gain(A,.5),struct.pack("<hh",6000,-4000)*256)

    def test_status_and_drop_phases(self):
        st=state();s=cap.Source(CONTROLLER,SINK,42);st.sources[SINK]=s
        for _ in range(cap.MAX_BLOCKS+3):s.put(A)
        s.take();s.sent()
        for _ in range(5):s.put(B)
        d=cap.CAPTURE_INFO.unpack(st.control(CONTROLLER,cap.CAPTURE_STATUS,socket.inet_aton(SINK)))
        self.assertEqual(d,(42,1,48,48,56,3,4,1))
        with self.assertRaises(ValueError):
            st.control("192.168.7.61",cap.CAPTURE_STATUS,socket.inet_aton(SINK))
        s.sink_end();self.assertEqual(s.snapshot()[1],0)

    def test_audio_idle_audio_same_tcp_session(self):
        # Real ingest and sink sockets; simulated native capture stops producing
        # for longer than both the old three-second and five-second deadlines.
        st=state();stop=threading.Event();errors=[]
        def producer(device,done):
            for _ in range(32):
                if done.wait(cap.PERIOD):return
                yield A
            if done.wait(5.4):return
            while not done.wait(cap.PERIOD):yield B
        listener=socket.socket();listener.bind(("127.0.0.1",0));listener.listen(1)
        listener.settimeout(3)
        port=listener.getsockname()[1]
        def ingest():
            try:
                conn,_=listener.accept();cap.ingest(conn,CONTROLLER,st)
            except Exception as e:errors.append(e)
        def upload():
            try:cap.upload("127.0.0.1",SINK,"fake:0",stop,port)
            except Exception as e:errors.append(e)
        t=threading.Thread(target=ingest,daemon=True);t.start()
        with patch.object(cap,"capture_blocks",producer):
            u=threading.Thread(target=upload,daemon=True);u.start()
            c=s=w=None
            try:
                until(lambda:SINK in st.pending)
                ident,action,sid=struct.unpack("!IBI",st.control(SINK,gw.ROUTE_POLL,bytes(4)))
                self.assertEqual(action,1)
                st.control(SINK,gw.ROUTE_POLL,struct.pack("!I",ident))
                source=st.sources[SINK]
                c,s=tcp_pair()
                def serve():
                    try:
                        with s:cap.serve_sink(s,SINK,source)
                    except (OSError,EOFError):pass
                    except Exception as e:errors.append(e)
                w=threading.Thread(target=serve,daemon=True);w.start()
                c.sendall(pcm.packet(pcm.OPEN,1,flags=0))
                self.assertEqual(pcm.recv_exact(c,pcm.HEADER.size+8),pcm.packet(pcm.OPEN,1,cap.FORMAT))
                seq=2;first=False;quiet=0;resumed=False;deadline=time.monotonic()+9
                while time.monotonic()<deadline:
                    frame=pcm.recv_exact(c,pcm.HEADER.size+pcm.BLOCK)
                    b=frame[pcm.HEADER.size:]
                    self.assertEqual(frame,pcm.packet(pcm.PCM,seq,b));seq+=1
                    if b==A:first=True
                    elif b==cap.SILENCE and first:quiet+=1
                    elif b==B:
                        resumed=True;break
                self.assertTrue(first);self.assertTrue(resumed)
                self.assertGreater(quiet,800)
                self.assertIs(st.sources[SINK],source)
                self.assertTrue(source.snapshot()[1])
                self.assertEqual(st.pending,{})
                self.assertEqual(errors,[])
            finally:
                stop.set();u.join(4)
                if c:c.close()
                if s:s.close()
                if w:w.join(3)
                listener.close();t.join(3)
            self.assertFalse(u.is_alive());self.assertFalse(t.is_alive())

    def test_driver_error_is_not_silenced(self):
        stop=threading.Event()
        def bad(device,done):
            raise OSError("driver failed")
            yield A
        with self.assertRaisesRegex(OSError,"driver failed"):
            list(cap.paced_blocks("fake:0",stop,producer=bad))
        self.assertTrue(stop.is_set())

if __name__=="__main__":unittest.main()
