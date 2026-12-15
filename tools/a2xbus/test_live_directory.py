import struct
import threading
import time
import unittest
from urllib.parse import parse_qs,urlsplit
from unittest.mock import patch
import a2xbus_radio_gateway as gw
from a2xbus_resource import ResourceClient
from live_directory import LiveDirectory,RadioBrowserProvider,RadioStation,PENDING,FAILED,public_url,SafeInternetRadioClient,modern_directory
from internet_radio_adapter import InternetRadioClient

def station(i):
    return RadioStation(str(i),f"Station {i}",f"https://radio.example.org/{i}","",tags="Jazz",bitrate=128)

class Fake:
    def __init__(self):self.calls=[];self.ready=threading.Event()
    def search(self,q,limit):
        self.calls.append((q,limit))
        assert self.ready.wait(3)
        return [station(i) for i in range(1,limit+1)]

class DirectoryTests(unittest.TestCase):
    def test_ported_parser_500(self):
        c=InternetRadioClient()
        urls=[]
        def page(url):
            urls.append(url)
            q=parse_qs(urlsplit(url).query)
            n=int(q.get("page",["/page1"])[0][5:])
            return "".join(f'<article><a href="https://radio.example.org/{i}.pls">.pls</a><h4>Station {i}</h4><p>Genres: jazz 128 Kbps</p></article>' for i in range((n-1)*20+1,n*20+1))
        with patch.object(c,"_request_html",side_effect=page):
            rows=c.search(name="",limit=500)
            self.assertEqual(len(rows),500)
            self.assertEqual(len(urls),25)
            self.assertEqual(parse_qs(urlsplit(urls[0]).query)["radio"],["all"])
            self.assertEqual(parse_qs(urlsplit(urls[-1]).query)["page"],["/page25"])
            rows=c.search(name="classic rock",limit=20)
            self.assertEqual(len(rows),20)
            self.assertEqual(parse_qs(urlsplit(urls[-1]).query)["radio"],["classic rock"])
    def test_redesigned_direct_stream_and_htmx(self):
        root="https://www.internet-radio.com/stations/classic%20rock/"
        html="""<table><tr><td><button
        data-stream-url="https://us3.internet-radio.com/proxy/crplanet?mp=/stream;"
        data-title="Classic Rock Planet Studio B"
        data-station-page="crplanet" aria-label="Play Classic Rock Planet Studio B">Play</button></td>
        <td><strong>Classic Rock Planet Studio B</strong> Genres: Classic Rock</td>
        <td>22 listeners 128 kbps</td></tr>
        <tr id="load-more-row"><td><button data-hx-get="?page=2&amp;genre=classic%20rock"
        data-hx-target="#load-more-row">Load more stations</button></td></tr></table>"""
        rows,next_url,_=modern_directory(html,root)
        self.assertEqual(len(rows),1)
        self.assertEqual(rows[0].best_url,"https://us3.internet-radio.com/proxy/crplanet?mp=/stream;")
        self.assertEqual(rows[0].name,"Classic Rock Planet Studio B")
        self.assertEqual(rows[0].bitrate,128)
        self.assertEqual(rows[0].clickcount,22)
        self.assertEqual(rows[0].tags,"Classic Rock")
        self.assertEqual(next_url,root+"?page=2&genre=classic%20rock")
        c=SafeInternetRadioClient()
        second='<tr><td><button data-stream-url="http://listen.classicrock109.com:10042/stream;" data-title="Classic Rock 109"></button></td><td>128 kbps</td></tr>'
        with patch.object(c,"_fetch_page",side_effect=[(html,root),(second,next_url)]) as f:
            rows=c.search(name="classic rock",limit=500)
            self.assertEqual(len(rows),2)
            self.assertEqual(rows[1].best_url,"http://listen.classicrock109.com:10042/stream;")
            f.assert_called_with(next_url,True,root)
        with self.assertRaises(ValueError):
            modern_directory(html.replace("?page=2&amp;genre=classic%20rock","https://evil.example/"),root)
    def test_modern_500(self):
        c=SafeInternetRadioClient()
        root="https://www.internet-radio.com/stations/all/"
        calls=[]
        def fetch(url,htmx=False,current_url=None):
            calls.append((url,htmx,current_url))
            n=int(parse_qs(urlsplit(url).query).get("page",["1"])[0])
            rows="".join(f'<tr><td><button data-stream-url="https://radio.example.org/{i}" data-title="Station {i}"></button></td></tr>' for i in range((n-1)*25+1,n*25+1))
            rows+=f'<tr id="load-more-row"><td><button data-hx-get="?page={n+1}" data-hx-target="#load-more-row">More</button></td></tr>'
            return rows,root if n==1 else url
        with patch.object(c,"_fetch_page",side_effect=fetch):
            rows=c.search(name="",limit=500)
        self.assertEqual(len(rows),500)
        self.assertEqual(len(calls),20)
        self.assertEqual(calls[1],(root+"?page=2",True,root))
    def test_live_gateway(self):
        fake=Fake()
        base={1:dict(id=1,name="Curated",genre="",url="https://example.org/curated",bitrate=128)}
        state=gw.State(base,1,.8,"TEST",providers={"B":fake})
        peer="127.0.0.1"
        self.assertTrue(state.control(peer,gw.DESCRIBE,b"")[2]&0x80)
        request=b"\0\0@B:"
        reply=state.control(peer,gw.SEARCH_SMALL,request)
        self.assertEqual(gw.SEARCH_HEADER.unpack_from(reply),(0,PENDING,0))
        self.assertEqual(state.control(peer,gw.STATUS,b""),struct.pack("!II",1,0))
        self.assertEqual(gw.SEARCH_HEADER.unpack_from(state.control(peer,gw.SEARCH_SMALL,b"\0\0@I:")),(0,FAILED,0))
        fake.ready.set()
        deadline=time.monotonic()+3
        while True:
            reply=state.control(peer,gw.SEARCH_SMALL,request)
            if gw.SEARCH_HEADER.unpack_from(reply)[1]!=PENDING:break
            if time.monotonic()>deadline:self.fail("worker timeout")
            time.sleep(.01)
        self.assertEqual(gw.SEARCH_HEADER.unpack_from(reply),(0,500,3))
        self.assertEqual(len(reply),203)
        self.assertEqual(fake.calls,[("",500)])
        self.assertEqual(gw.SEARCH_HEADER.unpack_from(state.control(peer,gw.SEARCH,struct.pack("!H",496)+b"@B:")),(496,500,4))
        sid=gw.RECORD.unpack_from(reply,5)[0]
        self.assertEqual(state.control(peer,gw.SELECT,struct.pack("!I",sid)),struct.pack("!I",sid))
        self.assertEqual(state.station(sid)["url"],"https://radio.example.org/1")
        lookup=state.control(peer,gw.LOOKUP,struct.pack("!I",sid))
        self.assertEqual(gw.RECORD.unpack_from(lookup,5)[0],sid)
        self.assertEqual(gw.SEARCH_HEADER.unpack_from(state.control(peer,gw.SEARCH_SMALL,b"\0\0")),(0,1,1))
        self.assertEqual(len(base),1)
    def test_keyword_union(self):
        p=RadioBrowserProvider()
        with patch.object(p,"request",side_effect=[[station(1),station(2)],[station(2),station(3)]]) as r:
            self.assertEqual({s.stationuuid for s in p.search("jazz")},{"1","2","3"})
            self.assertEqual(r.call_args_list[0].kwargs,{"name":"jazz"})
            self.assertEqual(r.call_args_list[1].kwargs,{"tag":"jazz"})
    def test_client_sentinels(self):
        c=ResourceClient("127.0.0.1")
        with patch.object(c,"rpc",return_value=struct.pack("!HHB",0,PENDING,0)) as r:
            self.assertEqual(c.search("jazz",view="internet-radio")["state"],"pending")
            r.assert_called_once_with(gw.SEARCH,b"\0\0@I:jazz")
    def test_private_literal_rejection(self):
        for u in ("http://localhost/live","http://127.0.0.1/live","http://169.254.169.254/a","file:///etc/passwd","http://10.0.0.2/live"):
            with self.assertRaises(ValueError):public_url(u)
if __name__=="__main__":unittest.main()
