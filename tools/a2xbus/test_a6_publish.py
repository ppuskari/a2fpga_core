"""Host-side A6 AXB1 protocol regression; no audio device or FPGA needed."""
import socket
import threading
import time
import unittest
from unittest.mock import patch

import a2xbus_publish as pub
import a2xbus_radio as pcm
from a2xbus_capture import FORMAT, SOURCE_PCM

SOURCE = '192.168.7.72'
LISTENER = '192.168.5.235'
OTHER = '192.168.7.61'


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.registry = pub.Registry([SOURCE], [(LISTENER, SOURCE)])
        self.threads = []
        self.sockets = []

    def connection(self, peer):
        # TCP pair, not socketpair: TCP_NODELAY must work on Windows and Unix.
        # Supply explicit peer identities to the protocol handler.
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
            server.bind(('127.0.0.1', 0))
            server.listen(1)
            client = socket.create_connection(server.getsockname(), timeout=3)
            conn, _ = server.accept()
        self.sockets.append(client)
        worker = threading.Thread(target=pub.handle,
                                  args=(conn, peer, self.registry), daemon=True)
        worker.start()
        self.threads.append(worker)
        return client

    def tearDown(self):
        for client in self.sockets:
            client.close()
        for worker in self.threads:
            worker.join(6)
            self.assertFalse(worker.is_alive())
        self.assertFalse(self.registry.sources)

    def test_publish_and_subscribe_exact_pcm(self):
        tx = self.connection(SOURCE)
        self.assertEqual(pub.request(tx, pub.PUBLISH, FORMAT), FORMAT)
        self.assertEqual(pub.request(self.connection(LISTENER), pub.LIST),
                         socket.inet_aton(SOURCE))
        self.assertEqual(pub.request(self.connection(OTHER), pub.LIST), b'')
        rx = self.connection(LISTENER)
        rx.sendall(pcm.packet(pub.SUBSCRIBE, 1, socket.inet_aton(SOURCE), flags=0))
        deadline = time.monotonic() + 2
        while True:
            with self.registry.lock:
                if self.registry.sources.get(SOURCE):
                    break
            self.assertLess(time.monotonic(), deadline, 'subscriber did not attach')
            time.sleep(0.005)
        blocks = [bytes([i]) * pcm.BLOCK for i in range(16)]
        for seq, data in enumerate(blocks, 2):
            tx.sendall(pcm.packet(SOURCE_PCM, seq, data, flags=0))
        self.assertEqual(pcm.recv_exact(rx, pcm.HEADER.size + len(FORMAT)),
                         pcm.packet(pub.SUBSCRIBE, 1, FORMAT))
        for seq, data in enumerate(blocks, 2):
            self.assertEqual(pcm.recv_exact(rx, pcm.HEADER.size + pcm.BLOCK),
                             pcm.packet(pcm.PCM, seq, data))

    def test_reject_unauthorized_and_malformed_open(self):
        with self.assertRaises(EOFError):
            pub.request(self.connection(OTHER), pub.PUBLISH, FORMAT)
        bad = self.connection(SOURCE)
        pkt = bytearray(pcm.packet(pub.PUBLISH, 1, FORMAT, flags=0))
        pkt[-1] ^= 1
        bad.sendall(pkt)
        self.assertEqual(bad.recv(1), b'')
        tx = self.connection(SOURCE)
        self.assertEqual(pub.request(tx, pub.PUBLISH, FORMAT), FORMAT)
        with self.assertRaises(EOFError):
            pub.request(self.connection(SOURCE), pub.PUBLISH, FORMAT)
        with self.assertRaises(EOFError):
            pub.request(self.connection(OTHER), pub.SUBSCRIBE, socket.inet_aton(SOURCE))

    def test_listener_reconnect_after_eof(self):
        stop=threading.Event()
        calls=[]
        def fake(host,source,event,port):
            calls.append(port)
            if len(calls)==1:
                raise EOFError("source temporarily unavailable")
            yield b"first"
            if len(calls)==2:
                raise ConnectionResetError("server restarted")
            yield b"second"
        with patch.object(pub,"subscribe_blocks",fake):
            stream=pub.resilient_subscribe_blocks("host",SOURCE,stop,retry_min=0.001,retry_max=0.002)
            try:
                self.assertEqual(next(stream),b"first")
                self.assertEqual(next(stream),b"first")
                self.assertEqual(next(stream),b"second")
                self.assertEqual(len(calls),3)
            finally:
                stop.set();stream.close()
        def invalid(*args):
            raise ValueError("invalid subscriber PCM")
            yield b""
        with patch.object(pub,"subscribe_blocks",invalid):
            with self.assertRaisesRegex(ValueError,"invalid subscriber PCM"):
                next(pub.resilient_subscribe_blocks("host",SOURCE,threading.Event(),retry_min=0.001))

    def test_listener_queue_bounds_and_isolation(self):
        fast, slow = pub.Listener(), pub.Listener()
        for i in range(pub.MAX_BLOCKS + 5):
            data = bytes([i])*pcm.BLOCK
            fast.put(data)
            slow.put(data)
            self.assertEqual(fast.take(), data)
        self.assertEqual(fast.drops, 0)
        self.assertEqual(slow.drops, 5)
        self.assertEqual(slow.take(), bytes([5])*pcm.BLOCK)
        fast.close()
        with self.assertRaises(EOFError):
            fast.take()


if __name__ == '__main__':
    unittest.main()
