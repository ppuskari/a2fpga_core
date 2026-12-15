import socket, threading, unittest, struct
import a2xbus_radio_gateway as g
from a2xbus_resource import ResourceClient, discover
class ResourceTests(unittest.TestCase):
    def test_control_and_discovery(self):
        cat={i:dict(id=i,name=f"Jazz {i}",genre="Jazz",bitrate=128,url="https://example.invalid/a") for i in range(1,10)}
        state=g.State(cat,1,0.8,"TEST")
        with g.ControlServer(("127.0.0.1",0),g.ControlHandler) as tcp:
            port=tcp.server_address[1]
            state.control_port=port
            with g.DiscoveryServer(("127.0.0.1",port),g.DiscoveryHandler) as udp:
                for s in (tcp,udp):
                    s.state=state;s.allowed={"127.0.0.1"}
                workers=[threading.Thread(target=s.serve_forever,daemon=True) for s in (tcp,udp)]
                for w in workers:w.start()
                try:
                    c=ResourceClient("127.0.0.1",port)
                    self.assertEqual(c.describe()["name"],"TEST")
                    self.assertEqual(discover("127.0.0.1",port,0.2)[0]["control_port"],port)
                    self.assertEqual(len(c.search("jazz")["stations"]),8)
                    self.assertEqual(len(c.search("jazz",8)["stations"]),1)
                    data=c.rpc(g.SEARCH_SMALL,b"\0\0jazz")
                    self.assertEqual(len(data),203)
                    self.assertEqual(g.SEARCH_HEADER.unpack_from(data),(0,9,3))
                    self.assertEqual(c.select(9),9)
                    self.assertEqual(c.status(),dict(selected=9,active=0))
                    with self.assertRaises(ValueError):c.select(99)
                finally:
                    for s in (tcp,udp):s.shutdown()
                    for w in workers:w.join()
if __name__=="__main__":unittest.main()
