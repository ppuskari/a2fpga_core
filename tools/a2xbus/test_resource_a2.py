import unittest, tempfile, threading, socket, struct, json
from pathlib import Path
from unittest.mock import patch
import a2xbus_radio_gateway as g
import a2xbus_radio as pcm
from a2xbus_resource import ResourceClient
from a2radio_profiles import Profiles
from import_radio_browser import merge_candidates
from import_internet_radio import parse_playlist, merge

def catalog():
    return {i:dict(id=i,name=f"Jazz {i}",genre="Jazz",bitrate=128,url=f"https://example.invalid/{i}") for i in range(1,10)}
class A2Tests(unittest.TestCase):
    def test_persistence(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"profiles.json"
            a=Profiles(p)
            for i in (2,4,2):a.change("gateway1",i,"favorites")
            a.change("gateway1",3,"history")
            a.change("gateway1",2,"history")
            a.change("gateway1",3,"history")
            b=Profiles(p)
            self.assertEqual(b.get("gateway1","favorites"),[2,4])
            self.assertEqual(b.get("gateway1","history"),[3,2])
            self.assertEqual(b.get("gateway2","favorites"),[])
            b.change("gateway1",2,"favorites",False)
            self.assertEqual(b.get("gateway1","favorites"),[4])
            state=g.State(catalog(),1,0.8,"TEST")
            with self.assertRaises(ValueError):state.control("127.0.0.1",g.FAVORITE_SET,struct.pack("!IB",2,1))
            self.assertFalse(hasattr(state,"profiles"))
    def test_lookup(self):
        state=g.State(catalog(),1,0.8,"TEST")
        b=state.control("127.0.0.1",g.LOOKUP,struct.pack("!III",4,99,1))
        self.assertEqual(g.SEARCH_HEADER.unpack_from(b),(0,3,3))
        self.assertEqual([g.RECORD.unpack_from(b,5+i*66)[0] for i in range(3)],[4,99,1])
        self.assertIn(b"unavailable",b)
    def test_route(self):
        a,b,c="127.0.0.1","127.0.0.2","127.0.0.3"
        state=g.State(catalog(),1,0.8,"TEST",routes=[(a,b)])
        payload=socket.inet_aton(b)+struct.pack("!BI",1,4)
        with self.assertRaises(ValueError):state.control(c,g.ROUTE_SET,payload)
        with self.assertRaises(ValueError):state.control(c,g.ROUTE_POLL,bytes(4))
        ident=state.control(a,g.ROUTE_SET,payload)
        reply=state.control(b,g.ROUTE_POLL,bytes(4))
        self.assertEqual(reply,ident+struct.pack("!BI",1,4))
        self.assertEqual(state.control(b,g.ROUTE_POLL,bytes(4)),reply)
        self.assertEqual(state.control(b,g.ROUTE_POLL,ident),bytes(9))
        self.assertEqual(state.selected[b],4)
        self.assertNotIn(a,state.selected)
        stop=state.control(a,g.ROUTE_SET,socket.inet_aton(b)+struct.pack("!BI",2,0))
        self.assertEqual(state.control(b,g.ROUTE_POLL,ident),stop+struct.pack("!BI",2,0))
        with patch("a2xbus_radio_gateway.time.monotonic",return_value=10**15):
            self.assertEqual(state.control(b,g.ROUTE_POLL,bytes(4)),bytes(9))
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
    def test_internet_radio_import(self):
        entries=parse_playlist('#EXTM3U\n#EXTINF:-1,Test Jazz\nhttps://radio.example.org/live\n','', 'Jazz')
        entries+=parse_playlist('[playlist]\nFile1=https://radio.example.org/live\nTitle1=Duplicate\nFile2=https://other.example.org/live\nTitle2=Second\n')
        entries += [dict(url=u) for u in ('http://radio.example.org/live','https://127.0.0.1/live','https://192.168.7.1/live','https://localhost/live','file:///etc/passwd','https://radio.example.org/listen.pls')]
        rows,added,skipped=merge(catalog(),entries)
        self.assertEqual((added,skipped),(2,7))
        self.assertEqual(rows[-2]['name'],'Test Jazz')
        self.assertEqual(rows[-1]['name'],'Second')
        self.assertEqual(rows[-1]['id']>>30,1)
        again,n,_=merge({e['id']:e for e in rows},entries)
        self.assertEqual(n,0);self.assertEqual(again,rows)
        self.assertEqual(merge(catalog(),entries)[0],rows)
        self.assertIn('internet-radio.com',rows[-1]['search'])
        self.assertEqual(merge(catalog(),[dict(url='http://radio.example.org/live')],True)[1],1)
    def test_catalog(self):
        p=Path(__file__).with_name("radio_catalog.json")
        self.assertEqual(len(g.load_catalog(p)),9)
if __name__=="__main__":unittest.main()
