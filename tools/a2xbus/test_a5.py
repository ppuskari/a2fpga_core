"""A5 client-side state, complete directory paging and metadata regressions."""
import io
import struct
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch
from a2radio_profiles import Profiles
from a2xbus_resource import ResourceClient
import a2xbus_radio as pcm
import a2xbus_radio_gateway as gw

def station(i):
    return dict(id=i,name=f"Station {i}",genre="Jazz",bitrate=128)

class A5(unittest.TestCase):
    def test_complete_500(self):
        c=ResourceClient("gateway")
        calls=[]
        def search(q,offset,view):
            calls.append((q,offset,view))
            return dict(offset=offset,total=500,stations=[station(i+1) for i in range(offset,min(500,offset+8))])
        with patch.object(c,"search",side_effect=search):
            p=c.search_all("jazz","radio-browser")
        self.assertEqual([x["id"] for x in p["stations"]],list(range(1,501)))
        self.assertEqual(len(calls),63)
        self.assertEqual(calls[-1],("jazz",496,"radio-browser"))
        self.assertEqual(p["stations"][0]["query"],"jazz")
        self.assertEqual(p["stations"][-1]["view"],"radio-browser")
    def test_cancel_and_snapshot_change(self):
        c=ResourceClient("gateway")
        stop=threading.Event();stop.set()
        with self.assertRaises(InterruptedError):c.search_all(cancel=stop)
        with patch.object(c,"search",side_effect=[dict(total=16,stations=[station(1)]),dict(total=17,stations=[station(2)])]):
            with self.assertRaises(ValueError):c.search_all()
    def test_client_owned_recovery(self):
        with tempfile.TemporaryDirectory() as temp:
            path=Path(temp)/"profiles.json"
            c=ResourceClient("gateway",profiles=Profiles(path))
            row={**station(123),"view":"internet-radio","query":"jazz"}
            c.favorite(123,True,row);c.note_play(123,row)
            c.profiles.save_settings(c.profile_key,view="internet-radio",destination="192.168.7.72",query="jazz")
            # A new client and empty gateway registry after restart.
            other=ResourceClient("gateway",profiles=Profiles(path))
            self.assertEqual(other.profiles.settings(other.profile_key)["query"],"jazz")
            self.assertEqual(other.profiles.get(other.profile_key,"favorites"),[123])
            self.assertEqual(other.profiles.locator(other.profile_key,123)["view"],"internet-radio")
            with patch.object(other,"lookup",return_value=[dict(id=123,name="[Station unavailable]",genre="",bitrate=0)]):
                self.assertTrue(other.search(view="favorites")["stations"][0]["unavailable"])
                with patch.object(other,"search_all",return_value=dict(stations=[row])) as search:
                    self.assertEqual(other.restore(123),123)
                    search.assert_called_once_with("jazz","internet-radio",cancel=None)
                with patch.object(other,"search_all",return_value=dict(stations=[station(124)])):
                    with self.assertRaises(ValueError):other.restore(123)
            self.assertEqual(other.profiles.get(other.profile_key,"favorites"),[123])
    def test_icy_metadata(self):
        titles=[]
        pcm.drain_metadata(io.BytesIO(b"[https @ 123] unrelated log\n[http @ 456] Metadata update for StreamTitle: New Order - Blue Monday\n[http @ 456] Metadata update for StreamUrl: https://example.org\n"),titles.append)
        self.assertEqual(titles,["New Order - Blue Monday"])
        base={1:dict(id=1,name="One",genre="",url="https://example.org/live",bitrate=128)}
        state=gw.State(base,1,.8,"A5",routes=[("192.168.5.235","192.168.7.72")],metadata=True)
        sink="192.168.7.72";state.active[sink]=1
        state.update_title(sink,2,"Wrong session")
        self.assertEqual(state.control(sink,gw.NOW_PLAYING,b""),struct.pack("!IB",1,1))
        state.update_title(sink,1,titles[0])
        reply=state.control(sink,gw.NOW_PLAYING,b"")
        self.assertEqual(reply[5:].decode(),titles[0])
        import socket
        self.assertEqual(state.control("192.168.5.235",gw.NOW_PLAYING,socket.inet_aton(sink)),reply)
        with self.assertRaises(ValueError):state.control("192.168.7.61",gw.NOW_PLAYING,socket.inet_aton(sink))
        compact=state.control(sink,gw.SEARCH_SMALL,b"\0\0@N:")
        self.assertEqual(len(compact),71)
        self.assertEqual(gw.SEARCH_HEADER.unpack_from(compact),(0,1,1))
        self.assertEqual(gw.RECORD.unpack_from(compact,5)[2].strip(),b"New Order - Blue Monday")
        state.active.clear()
        self.assertEqual(state.control(sink,gw.SEARCH_SMALL,b"\0\0@N:"),struct.pack("!HHB",0,0,0))
if __name__=="__main__":unittest.main()
