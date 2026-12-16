"""Capture relay protocol tests (no Windows hardware dependencies)."""
import socket
import struct
import threading
import time
import unittest
import a2xbus_radio as pcm
import a2xbus_radio_gateway as gw
import a2xbus_capture as cap

CONTROLLER="192.168.5.235"
SINK="192.168.7.72"
BLOCK=bytes(range(256))*4
def state():
    return gw.State({1:dict(id=1,name="Radio",genre="",url="https://example.org/live",bitrate=128)},1,.8,"A5",routes=[(CONTROLLER,SINK)])
def until(predicate,timeout=3):
    deadline=time.monotonic()+timeout
    while not predicate():
        if time.monotonic()>=deadline:raise AssertionError("condition timed out")
        time.sleep(.005)
def tcp_pair():
    with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1",0));listener.listen(1)
        client=socket.create_connection(listener.getsockname(),2)
        server,_=listener.accept()
    client.settimeout(2);server.settimeout(2)
    return client,server

class CaptureTests(unittest.TestCase):
    def test_bounded_queue(self):
        s=cap.Source(CONTROLLER,SINK,42)
        for i in range(cap.MAX_BLOCKS+7):s.put(bytes([i])*1024)
        self.assertEqual(s.dropped,7)
        self.assertEqual(len(s.blocks),cap.MAX_BLOCKS)
        self.assertEqual(s.take(),bytes([7])*1024)
        s.close()
        with self.assertRaises(EOFError):s.take()
    def test_uplink_and_unchanged_sink(self):
        st=state()
        client,server=socket.socketpair()
        client.settimeout(3)
        worker=threading.Thread(target=cap.ingest,args=(server,CONTROLLER,st),daemon=True);worker.start()
        sink_client=sink_server=sink_worker=None
        errors=[]
        try:
            client.sendall(pcm.packet(cap.SOURCE_OPEN,1,socket.inet_aton(SINK)+cap.FORMAT,flags=0))
            h=pcm.recv_exact(client,pcm.HEADER.size);body=pcm.recv_exact(client,4)
            self.assertEqual(h,pcm.packet(cap.SOURCE_OPEN,1,body)[:pcm.HEADER.size])
            sid=struct.unpack("!I",body)[0]
            for seq in range(2,2+cap.PREFILL):client.sendall(pcm.packet(cap.SOURCE_PCM,seq,BLOCK,flags=0))
            until(lambda:SINK in st.pending)
            poll=st.control(SINK,gw.ROUTE_POLL,bytes(4));ident,action,selected=struct.unpack("!IBI",poll)
            self.assertEqual((action,selected),(1,sid))
            self.assertEqual(st.selected[SINK],sid)
            self.assertEqual(st.control(SINK,gw.ROUTE_POLL,struct.pack("!I",ident)),bytes(9))
            sink_client,sink_server=tcp_pair()
            source=st.sources[SINK]
            def sink_run():
                try:
                    with sink_server:cap.serve_sink(sink_server,SINK,source)
                except (OSError,EOFError,ValueError) as exc:errors.append(exc)
            sink_worker=threading.Thread(target=sink_run,daemon=True);sink_worker.start()
            sink_client.sendall(pcm.packet(pcm.OPEN,1,flags=0))
            self.assertEqual(pcm.recv_exact(sink_client,pcm.HEADER.size+8),pcm.packet(pcm.OPEN,1,cap.FORMAT))
            self.assertEqual(pcm.recv_exact(sink_client,pcm.HEADER.size+1024),pcm.packet(pcm.PCM,2,BLOCK))
            client.close();worker.join(3)
            self.assertFalse(worker.is_alive())
            sink_worker.join(3)
            self.assertFalse(sink_worker.is_alive())
            self.assertNotIn(SINK,st.sources)
            self.assertEqual(st.selected[SINK],st.default)
            self.assertEqual(struct.unpack("!IBI",st.control(SINK,gw.ROUTE_POLL,bytes(4)))[1:],(2,0))
        finally:
            client.close()
            if sink_client:sink_client.close()
            if sink_server:sink_server.close()
            worker.join(3)
    def test_reject_unauthorized_and_bad_crc(self):
        st=state()
        c,s=socket.socketpair();c.settimeout(2)
        t=threading.Thread(target=cap.ingest,args=(s,"192.168.7.61",st),daemon=True);t.start()
        with c:
            c.sendall(pcm.packet(cap.SOURCE_OPEN,1,socket.inet_aton(SINK)+cap.FORMAT,flags=0))
            self.assertEqual(c.recv(1),b"")
        t.join(2);self.assertEqual(st.sources,{})
        c,s=socket.socketpair()
        with c,s:
            frame=bytearray(pcm.packet(cap.SOURCE_PCM,2,BLOCK,flags=0));frame[-1]^=1
            c.sendall(frame)
            with self.assertRaises(ValueError):cap.recv_frame(s,cap.SOURCE_PCM,2,1024)
    def test_new_radio_selection_not_overwritten_on_disconnect(self):
        st=state()
        c,s=socket.socketpair();c.settimeout(3)
        t=threading.Thread(target=cap.ingest,args=(s,CONTROLLER,st),daemon=True);t.start()
        with c:
            c.sendall(pcm.packet(cap.SOURCE_OPEN,1,socket.inet_aton(SINK)+cap.FORMAT,flags=0))
            pcm.recv_exact(c,pcm.HEADER.size+4)
            for seq in range(2,2+cap.PREFILL):c.sendall(pcm.packet(cap.SOURCE_PCM,seq,BLOCK,flags=0))
            until(lambda:SINK in st.pending)
            st.control(SINK,gw.ROUTE_POLL,bytes(4))
            st.control(CONTROLLER,gw.ROUTE_SET,socket.inet_aton(SINK)+struct.pack("!BI",1,1))
        t.join(3)
        self.assertEqual(st.pending[SINK][1:3],(1,1))
if __name__=="__main__":unittest.main()
