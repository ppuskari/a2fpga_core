#!/usr/bin/env python3
"""Host-side loopback protocol test. Does not exercise BL616 or USB."""
import socket
import threading
import time
import unittest
import pi_link_server as server

class Protocol(unittest.TestCase):
    def setUp(self):
        self.client, self.peer = socket.socketpair()
        self.client.settimeout(5)
        self.errors = []
        def serve():
            with self.peer:
                try:
                    server.session(self.peer)
                except EOFError:
                    pass
                except Exception as exc:
                    self.errors.append(exc)
        self.thread = threading.Thread(target=serve, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.client.close()
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())

    def header(self, op, length):
        return server.HEADER.pack(server.MAGIC, op, length)

    def read(self, n):
        return server.exact(self.client, n, time.monotonic() + 5)

    def test_full_exchange(self):
        for i in range(16):
            data = server.pattern(i * 32, 32)
            # Deliberately fragment the wire header.
            h = self.header(1, len(data))
            self.client.sendall(h[:5])
            self.client.sendall(h[5:] + data)
            self.assertEqual(self.read(12), self.header(0x81, 32))
            self.assertEqual(self.read(32), data)
        n = server.MAX_BYTES
        self.client.sendall(self.header(2, n))
        self.assertEqual(self.read(12), self.header(0x82, n))
        for off in range(0, n, 1024):
            self.assertEqual(self.read(1024), server.pattern(off, 1024))
        self.client.sendall(self.header(3, n))
        for off in range(0, n, 1024):
            self.client.sendall(server.pattern(off, 1024))
        self.assertEqual(self.read(12), self.header(0x83, n))
        self.assertFalse(self.errors)

    def test_corrupt_upload(self):
        self.client.sendall(self.header(3, 4) + b"bad!")
        self.assertEqual(self.client.recv(12), b"")
        self.assertIsInstance(self.errors[0], ValueError)

    def test_oversize(self):
        self.client.sendall(self.header(2, server.MAX_BYTES + 1))
        self.assertEqual(self.client.recv(12), b"")
        self.assertIsInstance(self.errors[0], ValueError)

if __name__ == "__main__":
    unittest.main()
