"""Loopback transport contract test; no audio device or renderer required."""
import socket
import tempfile
import threading
import unittest
from pathlib import Path
from a2xbus_audio_replay import stream
from a2xbus_radio import HEADER, FORMAT, OPEN, PCM, packet, recv_exact

class ReplayTest(unittest.TestCase):
    def test_wire(self):
        with tempfile.TemporaryDirectory() as tmp:
            pcm=Path(tmp)/"test.pcm"
            data=bytes(range(256))*4
            pcm.write_bytes(data)
            with socket.socket() as listener:
                listener.bind(("127.0.0.1",0))
                listener.listen(1)
                listener.settimeout(3)
                errors=[]
                def worker():
                    try:
                        conn,_=listener.accept()
                        with conn:
                            stream(conn,pcm)
                    except (OSError,EOFError):
                        pass
                    except Exception as exc:
                        errors.append(exc)
                t=threading.Thread(target=worker,daemon=True)
                t.start()
                with socket.create_connection(listener.getsockname(),3) as client:
                    client.sendall(packet(OPEN,1,flags=0))
                    expected=packet(OPEN,1,FORMAT.pack(44100,2,16,1,0))
                    self.assertEqual(recv_exact(client,len(expected)),expected)
                    for seq in range(2,5):
                        expected=packet(PCM,seq,data)
                        self.assertEqual(recv_exact(client,len(expected)),expected)
                t.join(6)
                self.assertFalse(t.is_alive())
                self.assertEqual(errors,[])

if __name__=="__main__":
    unittest.main()
