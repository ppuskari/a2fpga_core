#!/usr/bin/env python3
"""Loopback regression for A1.1 control protocol; no Internet required."""
import json
import struct
import tempfile
import threading
import unittest
from pathlib import Path
import a2xbus_radio_gateway as gw
import a2xbus_radio_ctl as ctl

class GatewayTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        p = Path(self.tmp.name) / "catalog.json"
        p.write_text(json.dumps([
            dict(id=i, name=f"Station {i}", genre="Jazz" if i < 11 else "Rock",
                 bitrate=128, url=f"https://example.org/{i}")
            for i in range(1, 13)
        ]))
        self.state = gw.State(gw.load_catalog(p), 1, 0.8, "TEST")
        self.server = gw.ControlServer(("127.0.0.1", 0), gw.ControlHandler)
        self.server.allowed = {"127.0.0.1"}
        self.server.state = self.state
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.thread.join()
        self.server.server_close()
        self.tmp.cleanup()

    def rpc(self, op, payload=b""):
        return ctl.rpc("127.0.0.1", self.server.server_address[1], None, op, payload)

    def test_caps(self):
        self.assertEqual(self.rpc(gw.CAPS)[:4], bytes((1, 1, 8, 7)))

    def test_pages(self):
        for offset, count in ((0, 8), (8, 2), (10, 0)):
            b = self.rpc(gw.SEARCH, struct.pack("!H", offset) + b"jazz")
            self.assertEqual(gw.SEARCH_HEADER.unpack_from(b), (offset, 10, count))
            self.assertEqual(len(b), 5 + count * gw.RECORD.size)
            if count:
                self.assertEqual(gw.RECORD.unpack_from(b, 5)[0], offset + 1)

    def test_selection_isolated_from_active(self):
        self.state.active["127.0.0.1"] = 1
        self.assertEqual(self.rpc(gw.SELECT, struct.pack("!I", 4)), struct.pack("!I", 4))
        self.assertEqual(struct.unpack("!II", self.rpc(gw.STATUS)), (4, 1))
        self.assertEqual(struct.unpack("!II", self.state.control("192.0.2.2", gw.STATUS, b"")), (1, 0))

    def test_bad_id_and_length(self):
        with self.assertRaisesRegex(ValueError, "unknown station"):
            self.rpc(gw.SELECT, struct.pack("!I", 99))
        with self.assertRaises(ValueError):
            self.rpc(gw.SEARCH, b"x")
        self.assertEqual(struct.unpack("!II", self.rpc(gw.STATUS)), (1, 0))

if __name__ == "__main__":
    unittest.main()
