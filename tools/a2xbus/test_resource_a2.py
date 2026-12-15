import unittest, tempfile, threading, socket, struct, json
from pathlib import Path
from unittest.mock import patch
import a2xbus_radio_gateway as g
import a2xbus_radio as pcm
from a2xbus_resource import ResourceClient
from import_radio_browser import merge_candidates

def catalog():
    return {i:dict(id=i,name=f"Jazz {i}",genre="Jazz",bitrate=128,url=f"https://example.invalid/{i}") for i in range(1,10)}
class A2Tests(unittest.TestCase):
    def test_persistence(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"profiles.json"
            state=g.State(catalog(),1,0.8,"TEST",state_path=p)
            a,b="127.0.0.1","127.0.0.2"
            for i in (2,4,2):
                state.control(a,g.FAVORITE_SET,struct.pack("!IB",i,1))
            state.note_play(a,3);state.note_play(a,2);state.note_play(a,3)
            state=g.State(catalog(),1,0.8,"TEST",state_path=p)
            self.assertEqual(state.profiles[a],dict(favorites=[2,4],history=[3,2]))
            self.assertEqual(g.SEARCH_HEADER.unpack_from(state.control(b,g.FAVORITES_SMALL,b"\0\0")),(0,0,0))
            self.assertEqual(g.SEARCH_HEADER.unpack_from(state.control(a,g.HISTORY_SMALL,b"\0\0")),(0,2,2))
            state.control(a,g.FAVORITE_SET,struct.pack("!IB",2,0))
            self.assertEqual(state.profiles[a]["favorites"],[4])
            with self.assertRaises(ValueError):state.control(a,g.FAVORITE_SET,struct.pack("!IB",9,2))
    def test_import(self):
        row=dict(stationuuid="abc",name="Test",url_resolved="https://example.invalid/new",bitrate=128,country="USA",tags="jazz")
        a=merge_candidates(catalog(),[row,row,dict(row,stationuuid="bad",url_resolved="http://localhost/")])
        b=merge_candidates(catalog(),[row])
        self.assertEqual(a,b);self.assertEqual(len(a),10)
        self.assertEqual(a[-1]["search"],"USA   jazz")
        self.assertEqual(a[0]["id"],1)
    def test_pcm_iterator(self):
        listener=socket.socket();listener.bind(("127.0.0.1",0));listener.listen(1)
        def server():
            with listener:
                conn,_=listener.accept()
                with conn:
                    assert pcm.recv_exact(conn,20)==pcm.packet(pcm.OPEN,1,b"",0)
                    conn.sendall(pcm.packet(pcm.OPEN,1,pcm.FORMAT.pack(44100,2,16,1,0)))
                    conn.sendall(pcm.packet(pcm.PCM,2,b"\x12\x34"*512))
        port=listener.getsockname()[1]
        t=threading.Thread(target=server);t.start()
        try:
            gen=ResourceClient("127.0.0.1").pcm_blocks(port)
            try:self.assertEqual(next(gen),b"\x12\x34"*512)
            finally:gen.close()
        finally:t.join()
    def test_catalog(self):
        p=Path(__file__).with_name("radio_catalog.json")
        self.assertEqual(len(g.load_catalog(p)),9)
if __name__=="__main__":unittest.main()
