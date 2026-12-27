"""Run after building audio/engine and installing FFmpeg. Uses loopback only."""
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
from a2xbus_radio import BLOCK, FORMAT, HEADER, OPEN, PCM, REPLAY_PORT, packet, recv_exact

def main():
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "pulse.txt"
        src.write_text("0 0 0 145\n0 0 7 62\n0 0 8 15\n200000 0 8 0\n")
        server = Path(__file__).with_name("a2xbus_audio_replay.py")
        proc = subprocess.Popen([sys.executable, str(server), str(src), "--chips", "4",
                                 "--allow", "127.0.0.1"], stdout=subprocess.PIPE)
        try:
            ready = proc.stdout.readline().decode().strip()
            if ready != "M11-A2 replay PCM 127.0.0.1:48727" or REPLAY_PORT != 48727:
                raise RuntimeError("Replay listener unavailable: " + ready)
            with socket.create_connection(("127.0.0.1", REPLAY_PORT), timeout=4) as conn:
                conn.sendall(packet(OPEN, 1, flags=0))
                expected = packet(OPEN, 1, FORMAT.pack(44100, 2, 16, 1, 0))
                if recv_exact(conn, len(expected)) != expected:
                    raise ValueError("Unexpected PCM format")
                for seq in range(2, 18):
                    raw = recv_exact(conn, HEADER.size + BLOCK)
                    data = raw[HEADER.size:]
                    if raw != packet(PCM, seq, data) or not any(data):
                        raise ValueError(f"Invalid or silent packet {seq}")
            print("PASS 48727, 16 non-silent sequential PCM packets with valid CRC")
        finally:
            proc.terminate()
            proc.wait(timeout=5)

if __name__ == "__main__":
    main()
