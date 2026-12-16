"""Real UDP gateway socket regression: authorized poll, ACK, retransmission, rejection."""
import socket
import struct
import threading
import unittest
import a2xbus_radio as pcm
from a2xbus_radio_gateway import State, DiscoveryServer, DiscoveryHandler, ROUTE_SET, ROUTE_POLL, DESCRIBE

class RouteUDP(unittest.TestCase):
    def test_poll(self):
        state=State({1:dict(id=1,name="test",url="http://example.com",genre="",bitrate=128)},1,0.8,"test",
                    routes=[("127.0.0.2","127.0.0.1")])
        with DiscoveryServer(("127.0.0.1",0),DiscoveryHandler) as server:
            server.allowed={"127.0.0.1","127.0.0.2"};server.state=state
            t=threading.Thread(target=server.serve_forever,kwargs={"poll_interval":0.02},daemon=True);t.start()
            try:
                with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as s, socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as other:
                    s.bind(("127.0.0.1",0));other.bind(("127.0.0.2",0))
                    s.settimeout(0.15);other.settimeout(0.15)
                    address=server.server_address
                    ident=state.control("127.0.0.2",ROUTE_SET,socket.inet_aton("127.0.0.1")+struct.pack("!BI",1,1))
                    req=pcm.packet(ROUTE_POLL,1,bytes(4),0)
                    def exchange(message):
                        s.sendto(message,address)
                        return s.recvfrom(128)[0]
                    expected=pcm.packet(ROUTE_POLL,1,ident+struct.pack("!BI",1,1),1)
                    self.assertEqual(exchange(req),expected)
                    self.assertEqual(exchange(req),expected)
                    self.assertEqual(exchange(pcm.packet(ROUTE_POLL,2,ident,0)),pcm.packet(ROUTE_POLL,2,bytes(9),1))
                    self.assertNotIn("127.0.0.1",state.pending)
                    other.sendto(req,address)
                    with self.assertRaises(socket.timeout):other.recvfrom(128)
                    for bad in (req[:-1],req+b"x",req[:16]+bytes(4)+req[20:]+b"x",
                                pcm.packet(ROUTE_POLL,0,bytes(4),0),
                                pcm.packet(ROUTE_SET,3,socket.inet_aton("127.0.0.1")+struct.pack("!BI",2,0),0)):
                        s.sendto(bad,address)
                        with self.assertRaises(socket.timeout):s.recvfrom(128)
                    response=exchange(pcm.packet(DESCRIBE,0,b"",0))
                    self.assertEqual(len(response),60)
                    self.assertEqual(response[5],DESCRIBE)
            finally:
                server.shutdown();t.join()
if __name__=="__main__":unittest.main()
