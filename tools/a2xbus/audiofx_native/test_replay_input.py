"""Exercise both AudioFX input paths without JUCE, hardware or an audio device."""
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace
import socket
import tempfile
import threading
import unittest
from unittest.mock import patch

import relay
from a2xbus_audio_replay import stream
from a2xbus_capture import CAPTURE_PORT


class ReplayInputTests(unittest.TestCase):
    def test_existing_gateway(self):
        args = SimpleNamespace(m11_host=None, host="gateway", source="192.0.2.5", port=48725)
        stop = threading.Event()
        with patch.object(relay.pub, "subscribe_blocks") as subscribe:
            self.assertIs(relay.input_blocks(args, stop), subscribe.return_value)
            subscribe.assert_called_once_with(args.host, args.source, stop, args.port)

    def test_direct_replay(self):
        self.assertNotEqual(relay.pcm.REPLAY_PORT, CAPTURE_PORT)
        block = bytes(range(256)) * 4
        with tempfile.TemporaryDirectory() as tmp, socket.socket() as listener:
            path = Path(tmp) / "test.pcm"
            path.write_bytes(block + b"abcd")
            listener.bind(("127.0.0.1", 0))
            listener.listen(1)
            listener.settimeout(3)
            host, port = listener.getsockname()
            args = SimpleNamespace(m11_host=host, m11_port=port, source=None)
            stop = threading.Event()
            errors = []

            def run():
                try:
                    conn, _ = listener.accept()
                    with conn:
                        stream(conn, path)
                except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                    pass
                except Exception as exc:
                    errors.append(exc)

            thread = threading.Thread(target=run, daemon=True)
            thread.start()
            with closing(relay.input_blocks(args, stop)) as blocks:
                self.assertEqual(next(blocks), block)
                self.assertEqual(next(blocks), b"abcd".ljust(1024, b"\0"))
                self.assertEqual(next(blocks), block)
                stop.set()
                self.assertIsNone(next(blocks, None))
            thread.join(6)
            self.assertFalse(thread.is_alive())
            self.assertEqual(errors, [])


if __name__ == "__main__":
    unittest.main()
