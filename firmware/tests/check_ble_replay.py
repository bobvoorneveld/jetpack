import os
import struct
import subprocess
import unittest
import zlib


def payload():
    points = []
    for index in range(101):
        points.append(struct.pack(
            "<IffIf", index * 1000, float(index), 0.0,
            index * 100_000, 100.0))
    cells = [struct.pack("<Iii", index * 1000, index, 0)
             for index in range(101)]
    cells += [struct.pack("<Iii", index * 8000, index, 0)
              for index in range(13)]
    return b"".join(points + cells)


def requests(data):
    yield f"upload b:101:101:13:{zlib.crc32(data):08x}"
    for offset in range(0, len(data), 64):
        yield f"upload d:{offset}:{data[offset:offset + 64].hex()}"
    yield "upload e"
    yield "control ride"


class BleReplay(unittest.TestCase):
    def test_10km_pause_end_reset(self):
        host = os.environ.get("JETPACK_HOST")
        self.assertIsNotNone(host, "Set JETPACK_HOST to tests/replay.cpp executable")
        commands = "\n".join(requests(payload())) + "\n"
        completed = subprocess.run(
            [host, "integration"], input=commands, text=True,
            capture_output=True, check=False)
        self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
        self.assertIn("PASS: BLE replay 10 km, pause, end, reset", completed.stdout)


if __name__ == "__main__":
    unittest.main()
