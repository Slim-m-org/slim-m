# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""python3 -m unittest discover -s scripts/lab/tests"""
import json
import socket
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from slimlab.relay import HOST, Hide, Line, Swap, Ways  # noqa: E402

BEHIND = {"door": 23080, "signal": 23085, "tcp": 23086, "udp": 23087}
SHOWN = {"door": 23000, "signal": 23085}
MINE = {"door": 23100, "signal": 23185, "tcp": 23186, "udp": 23187}


def frame(body, mask=b"\x01\x02\x03\x04"):
    head = bytes([0x82, 0x80 | len(body)]) if len(body) < 126 else bytes([0x82, 0xFE]) + len(body).to_bytes(2)
    return head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(body))


def body_of(data):
    size, head = data[1] & 127, 2
    if size == 126:
        size, head = int.from_bytes(data[2:4]), 4
    mask = data[head : head + 4]
    return bytes(b ^ mask[i % 4] for i, b in enumerate(data[head + 4 : head + 4 + size]))


class Words(unittest.TestCase):
    def test_an_address_cut_in_two_is_still_written_over(self):
        swap = Swap([(b"127.0.0.1:23000", b"127.0.0.1:23100")])
        told = swap.feed(b"go to 127.0.0.1") + swap.feed(b":23000/app") + swap.feed(b"", last=True)
        self.assertEqual(told, b"go to 127.0.0.1:23100/app")

    def test_the_end_that_was_no_address_comes_out_unchanged(self):
        swap = Swap([(b"127.0.0.1:23000", b"127.0.0.1:23100")])
        self.assertEqual(swap.feed(b"room 1"), b"room ")
        self.assertEqual(swap.feed(b"", last=True), b"1")

    def test_own_ports_are_hidden_and_the_length_stays(self):
        told = b'x{"candidate":"candidate:7 1 udp 2122260223 192.0.2.7 43601 typ host generation 0"}y' + b"z" * 100
        sent, hide = frame(told), Hide()
        out = b"".join(hide.feed(sent[i : i + 11]) for i in range(0, len(sent), 11))
        self.assertEqual(len(out), len(sent))
        self.assertEqual(body_of(out), told.replace(b" 43601 ", b" 00009 "))

    def test_other_frames_pass_untouched_one_after_the_other(self):
        sent, hide = frame(b"hello") + frame(b"") + frame(b"b" * 300), Hide()
        self.assertEqual(hide.feed(sent), sent)


class Conditions(unittest.TestCase):
    def test_loss_and_speed(self):
        line = Line()
        line.loss = 20
        lost = sum(line.packet(100, "up") is None for _ in range(5000))
        self.assertAlmostEqual(lost / 5000, 0.2, delta=0.03)
        line.calm()
        line.kbit = 100
        self.assertAlmostEqual(line.packet(1250, "up"), 0.1, delta=0.02)
        self.assertAlmostEqual(line.packet(1250, "up"), 0.2, delta=0.02)

    def test_what_does_not_fit_on_a_slow_line_is_thrown_away(self):
        line = Line()
        line.kbit = 100
        self.assertIsNone([line.packet(1250, "down") for _ in range(20)][-1])


class Relays(unittest.TestCase):
    """The relay in front of a small web server and an echo for packets."""

    @classmethod
    def setUpClass(cls):
        cls.server, cls.echo = socket.create_server((HOST, BEHIND["door"])), socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        cls.echo.bind((HOST, BEHIND["udp"]))
        for work in (cls._serve, cls._echo):
            threading.Thread(target=work, daemon=True).start()

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        (Path(self.folder.name) / "index.html").write_text("the app")
        self.ways = Ways()
        self.way = self.ways.add(MINE, BEHIND, SHOWN, self.folder.name)

    def tearDown(self):
        self.ways.close()
        self.folder.cleanup()

    @classmethod
    def _serve(cls):
        while True:
            link, _ = cls.server.accept()
            with link:
                cls.asked = link.recv(65536)
                body = b"come to 127.0.0.1:23000 or 127.0.0.1%3A23000"
                link.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(body) + body)

    @classmethod
    def _echo(cls):
        while True:
            data, who = cls.echo.recvfrom(2048)
            cls.echo.sendto(data, who)

    def get(self, path, timeout=3):
        with urllib.request.urlopen(self.way.url + path, timeout=timeout) as told:
            return told.read()

    def packet_comes_back(self):
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as app:
            app.settimeout(0.5)
            app.sendto(b"ping", (HOST, MINE["udp"]))
            try:
                return app.recv(2048) == b"ping"
            except TimeoutError:
                return False

    def test_app_files_and_server_answers(self):
        self.assertEqual(self.get("/app/"), b"the app")
        with self.assertRaises(urllib.error.HTTPError) as refused:
            self.get("/app/../secret")
        refused.exception.close()
        self.assertEqual(self.get("/version"), b"come to 127.0.0.1:23100 or 127.0.0.1%3A23100")
        self.assertIn(b"Host: 127.0.0.1:23000", self.asked)

    def test_the_web_app_says_which_build_it_is(self):
        (Path(self.folder.name) / "version.json").write_text('{"version":"1.0"}\n')
        self.assertEqual(json.loads(self.get("/app/version.json")), {"version": "1.0", "build": "lab"})

    def test_one_answer_can_be_given_instead(self):
        self.way.instead["/soundboard/x/audio"] = ("audio/ogg", b"OggS")
        with urllib.request.urlopen(self.way.url + "/soundboard/x/audio?a=1", timeout=3) as told:
            self.assertEqual(("audio/ogg", b"OggS"), (told.headers["Content-Type"], told.read()))
        self.assertIn(b"come to", self.get("/soundboard/y/audio"))

    def test_only_a_sent_message_is_noted(self):
        self.get("/channels/c1/messages")
        self.assertEqual(self.way.posted, [])
        begin = time.time()
        with urllib.request.urlopen(urllib.request.Request(self.way.url + "/channels/c1/messages", b"{}", method="POST"), timeout=3) as told:
            told.read()
        self.assertEqual(len(self.way.posted), 1)
        self.assertGreaterEqual(self.way.posted[0], begin)

    def test_cut_and_back(self):
        for how in ("link", "silent"):
            self.way.cut(how)
            with self.assertRaises(OSError):
                self.get("/version", timeout=0.7)
            self.assertFalse(self.packet_comes_back())
            self.way.back()
            self.assertIn(b"come to", self.get("/version"))
            self.assertTrue(self.packet_comes_back())

    def test_delay_counts_for_the_round_trip(self):
        self.way.slow(delay_ms=400)
        begin = time.monotonic()
        self.assertTrue(self.packet_comes_back())
        self.assertAlmostEqual(time.monotonic() - begin, 0.4, delta=0.1)


if __name__ == "__main__":
    unittest.main()
