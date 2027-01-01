# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The way of one friend to the Space: a small relay in front of the servers that can be cut, slowed and made lossy.

Each friend has an address of its own. The relay writes that address over the servers' own ones in all they say, so the
app comes back through the same relay with its calls too. Nothing of the machine's own network is touched.
"""
import asyncio
import contextlib
import mimetypes
import random
import re
import socket
import threading
import time
from pathlib import Path

HOST = "127.0.0.1"
HEAD_LIMIT = 1 << 18
RETRY_S = 0.2  # What a lost piece of a TCP stream costs until it was sent again.
QUEUE_S = 0.5  # A slow line keeps this much; what comes on top is thrown away.


class Line:
    """What the way is like at the moment. `delay_ms` is for the whole round trip, loss and speed for each direction."""

    def __init__(self):
        self.passed = {"up": 0, "down": 0, "lost": 0}
        self.pick = random.Random(7)
        self.cut = None
        self.calm()

    def calm(self):
        self.delay_ms = self.jitter_ms = self.loss = 0
        self.kbit = None
        self.free = {"up": 0.0, "down": 0.0}

    def _queue(self, size, way):
        """Seconds until the line has sent this piece after all before it."""
        now = time.monotonic()
        if not self.kbit:
            return 0.0
        self.free[way] = max(now, self.free[way]) + size * 8 / (self.kbit * 1000)
        return self.free[way] - now

    def _under_way(self):
        return max(0.0, (self.delay_ms + self.pick.uniform(-1, 1) * self.jitter_ms) / 2000)

    def stream(self, size, way):
        """When a piece of a TCP stream arrives: late when it was lost, but never missing."""
        self.passed[way] += size
        again = 0.0
        if self.pick.random() * 100 < self.loss:
            again, self.passed["lost"] = RETRY_S, self.passed["lost"] + 1
        return time.monotonic() + self._queue(size, way) + self._under_way() + again

    def packet(self, size, way):
        """Seconds until a UDP packet arrives, or None when it is lost."""
        now = time.monotonic()
        if self.cut or self.pick.random() * 100 < self.loss or (self.kbit and self.free[way] - now > QUEUE_S):
            self.passed["lost"] += 1
            return None
        self.passed[way] += size
        return self._queue(size, way) + self._under_way()


class Swap:
    """Writes the new addresses over the old ones in a stream. `held` is an end that may be the start of an address."""

    def __init__(self, pairs):
        self.pairs, self.held = pairs, b""

    def feed(self, data, last=False):
        data = self.held + data
        for old, new in self.pairs:
            data = data.replace(old, new)
        keep = 0 if last else max((n for old, _ in self.pairs for n in range(1, min(len(old), len(data) + 1)) if data.endswith(old[:n])), default=0)
        self.held = data[len(data) - keep :]
        return data[: len(data) - keep]


class Hide:
    """What the app says over a web socket, without the ports of its own addresses: the call server would else send straight there, past the relay."""

    held = b""  # Kept in `rest`: half a frame is never passed on, however long the other half takes.
    OWN = re.compile(rb"(candidate:\S+ \d+ \w+ \d+ \S+ )(\d+)(?= typ)")

    def __init__(self):
        self.rest = b""

    def feed(self, data, last=False):
        self.rest += data
        ready = b""
        while (size := self._size()) and len(self.rest) >= sum(size):
            head, long = size
            frame, self.rest = self.rest[: head + long], self.rest[head + long :]
            ready += self._told(frame, head)
        if last:
            ready, self.rest = ready + self.rest, b""
        return ready

    def _size(self):
        """How long the first frame's head and body are, or None while that cannot be told yet."""
        if len(self.rest) < 2:
            return None
        short, masked = self.rest[1] & 127, self.rest[1] >> 7
        more = {126: 2, 127: 8}.get(short, 0)
        if len(self.rest) < 2 + more:
            return None
        return 2 + more + 4 * masked, int.from_bytes(self.rest[2 : 2 + more]) if more else short

    def _told(self, frame, head):
        if not frame[1] >> 7:
            return frame
        mask, body = frame[head - 4 : head], frame[head:]
        plain = self._mask(body, mask)
        hidden = self.OWN.sub(lambda m: m[1] + b"9".rjust(len(m[2]), b"0"), plain)
        return frame if hidden == plain else frame[:head] + self._mask(hidden, mask)

    @staticmethod
    def _mask(body, mask):
        long = (mask * (len(body) // 4 + 1))[: len(body)]
        return (int.from_bytes(body) ^ int.from_bytes(long)).to_bytes(len(body))


def lines_of(head, drop=()):
    first, *rest = head.rstrip(b"\r\n").split(b"\r\n")
    return first, [line for line in rest if line.split(b":")[0].strip().lower() not in drop]


class Udp:
    """Call packets. Each of the app's own sockets gets one towards the call server, so that the answers find back."""

    def __init__(self, loop, line, port, to):
        self.loop, self.line, self.to, self.ups = loop, line, to, {}
        self.door = self._socket()
        self.door.bind((HOST, port))
        loop.add_reader(self.door, self._from_app)

    @staticmethod
    def _socket():
        made = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        made.setblocking(False)
        with contextlib.suppress(OSError):
            made.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
        return made

    def _later(self, data, way, send):
        wait = self.line.packet(len(data), way)
        if wait is None:
            return
        if wait > 0:
            self.loop.call_later(wait, self._now, send, data)
        else:
            self._now(send, data)

    @staticmethod
    def _now(send, data):
        with contextlib.suppress(OSError):
            send(data)

    def _from_app(self):
        with contextlib.suppress(OSError):
            data, app = self.door.recvfrom(65536)
            if app not in self.ups:
                up = self.ups[app] = self._socket()
                up.connect((HOST, self.to))
                self.loop.add_reader(up, self._from_server, up, app)
            self._later(data, "up", self.ups[app].send)

    def _from_server(self, up, app):
        with contextlib.suppress(OSError):
            data = up.recv(65536)
            self._later(data, "down", lambda packet: self.door.sendto(packet, app))

    def forget(self):
        """The app seems to come from somewhere else from now on, as after a change of networks."""
        for up in self.ups.values():
            self.loop.remove_reader(up)
            up.close()
        self.ups = {}

    def close(self):
        self.forget()
        self.loop.remove_reader(self.door)
        self.door.close()


class Way:
    """One friend's door, call signalling and call media. `ports` and `behind` name the same four: door, signal, tcp, udp."""

    def __init__(self, loop, ports, behind, shown, web):
        self.loop, self.ports, self.behind, self.web = loop, ports, behind, Path(web)
        self.line, self.servers, self.running, self.udp = Line(), [], set(), None
        told = [(f"{HOST}{colon}{shown[k]}", f"{HOST}{colon}{ports[k]}") for k in ("door", "signal") for colon in (":", "%3A")]
        told += [(f"{HOST} {behind[k]} typ", f"{HOST} {ports[k]} typ") for k in ("tcp", "udp")]
        self.down = [(old.encode(), new.encode()) for old, new in told]
        self.up = [(new, old) for old, new in self.down]
        self.instead = {}  # What this friend gets for a path in place of the server's answer: kind and bytes.
        self.served = {}  # When each of those was first asked for.
        self.posted = []  # When each message left the app, which tells sending late from seeing late.
        self.passing = asyncio.Event()
        self.passing.set()

    @property
    def url(self):
        return f"http://{HOST}:{self.ports['door']}"

    # What the scripts call, from another thread.
    def _do(self, work):
        return asyncio.run_coroutine_threadsafe(work, self.loop).result(20)

    def cut(self, how="link"):
        """link: every connection breaks and new ones are refused. silent: all stays open and nothing arrives."""
        self._do(self._cut(how))

    def back(self):
        """Whole again: not cut, not slow, nothing lost."""
        self._do(self._back())

    def slow(self, delay_ms=0, jitter_ms=0, loss=0, kbit=None):
        self.line.calm()
        self.line.delay_ms, self.line.jitter_ms, self.line.loss, self.line.kbit = delay_ms, jitter_ms, loss, kbit

    def change(self):
        """As from Wi-Fi to another network: what was open breaks, new connections work at once and come from elsewhere."""
        self._do(self._change())

    async def open(self):
        self.udp = Udp(self.loop, self.line, self.ports["udp"], self.behind["udp"])
        await self._listen()

    async def close(self):
        await self._hang_up()
        self.udp.close()

    async def _listen(self):
        for what, act in (("door", self._http), ("signal", self._http), ("tcp", self._raw)):
            serve = lambda reader, writer, what=what, act=act: self._guard(act(reader, writer, what), writer)
            self.servers.append(await asyncio.start_server(serve, HOST, self.ports[what], limit=HEAD_LIMIT))

    async def _hang_up(self):
        for server in self.servers:
            server.close()
        self.servers = []
        for task in list(self.running):
            task.cancel()
        await asyncio.gather(*self.running, return_exceptions=True)

    async def _cut(self, how):
        self.line.cut = how
        if how == "link":
            await self._hang_up()
        else:
            self.passing.clear()

    async def _back(self):
        self.line.cut = None
        self.line.calm()
        self.passing.set()
        if not self.servers:
            await self._listen()

    async def _change(self):
        self.udp.forget()
        await self._hang_up()
        await self._listen()

    async def _guard(self, work, writer):
        self.running.add(asyncio.current_task())
        try:
            await work
        except (OSError, asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.CancelledError):
            pass
        finally:
            writer.transport.abort() if self.line.cut == "link" else writer.close()
            self.running.discard(asyncio.current_task())

    # Streams.
    async def _raw(self, reader, writer, what):
        await self._join(reader, writer, what, b"", Swap(self.up))

    async def _http(self, reader, writer, what):
        while True:
            head = await reader.readuntil(b"\r\n\r\n")
            path = head.split(b" ", 2)[1].split(b"?")[0]
            if what == "door" and (path == b"/app" or path.startswith(b"/app/")):
                await self._file(writer, path.decode())
                continue
            if head.startswith(b"POST ") and b"/channels/" in path and path.endswith(b"/messages"):
                self.posted.append(time.time())
            if path.decode() in self.instead:
                kind, body = self.instead[path.decode()]
                self.served.setdefault(path.decode(), time.time())
                await self._answer(writer, "200 OK", kind, body)
                continue
            # Unpacked answers let the addresses be written over; one connection for each request keeps the sorting simple.
            first, rest = lines_of(head, (b"accept-encoding", b"sec-websocket-extensions"))
            socket_asked = any(line.lower().startswith(b"upgrade:") for line in rest)
            if not socket_asked:
                rest = [line for line in rest if not line.lower().startswith(b"connection:")] + [b"Connection: close"]
            swap = Swap(self.up)
            head = swap.feed(b"\r\n".join([first, *rest]) + b"\r\n\r\n", last=True)
            await self._join(reader, writer, what, head, Hide() if socket_asked else swap)
            return

    async def _file(self, writer, path):
        """The web app, as the web image serves it."""
        name = path.removeprefix("/app").lstrip("/") or "index.html"
        file = (self.web / name).resolve()
        if path == "/app":
            status, kind, body = "301 Moved Permanently\r\nLocation: /app/", "text/plain", b""
        elif file.is_relative_to(self.web.resolve()) and file.is_file():
            kind = {".js": "text/javascript", ".wasm": "application/wasm"}.get(file.suffix) or mimetypes.guess_type(name)[0] or "application/octet-stream"
            status, body = "200 OK", file.read_bytes()
            if name == "version.json" and b'"build"' not in body:  # Without it the server's pages offer no "Open in web".
                body = body.rstrip()[:-1] + b',"build":"lab"}'
        else:
            status, kind, body = "404 Not Found", "text/plain", b"not here"
        await self._answer(writer, status, kind, body)

    async def _answer(self, writer, status, kind, body):
        head = f"HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {len(body)}\r\nCache-Control: no-cache\r\n\r\n".encode()
        for at in range(0, len(body) + 1, 1 << 16):
            part = (head if not at else b"") + body[at : at + (1 << 16)]
            await asyncio.sleep(max(0.0, self.line.stream(len(part), "down") - time.monotonic()))
            await self.passing.wait()
            writer.write(part)
            await writer.drain()

    async def _join(self, reader, writer, what, first, told):
        there, back = await asyncio.open_connection(HOST, self.behind[what])
        try:
            both = [asyncio.ensure_future(self._pipe(reader, back, "up", told, first)), asyncio.ensure_future(self._pipe(there, writer, "down", Swap(self.down)))]
            try:
                await asyncio.wait(both, return_when=asyncio.FIRST_COMPLETED)
            finally:
                for task in both:
                    task.cancel()
                await asyncio.gather(*both, return_exceptions=True)
        finally:
            back.close()

    async def _pipe(self, reader, writer, way, told, ready=b""):
        """One direction of one connection. `told` writes over what must not be passed on as it is."""
        later = asyncio.Queue(64)
        giving = asyncio.ensure_future(self._give(later, writer))
        try:
            while True:
                if ready:
                    await later.put((self.line.stream(len(ready), way), ready))
                try:
                    new = await asyncio.wait_for(reader.read(1 << 16), 0.02 if told.held else None)
                except TimeoutError:
                    ready = told.feed(b"", last=True)  # It was no address after all.
                    continue
                ready = told.feed(new, last=not new)
                if not new:
                    await later.put((0, ready))
                    await later.put((0, None))
                    await giving
                    return
        finally:
            giving.cancel()

    async def _give(self, later, writer):
        while True:
            due, data = await later.get()
            await asyncio.sleep(max(0.0, due - time.monotonic()))
            await self.passing.wait()
            if data is None:
                return
            writer.write(data)
            await writer.drain()


class Ways:
    """All relays of one Space, in a thread of their own."""

    def __init__(self):
        self.loop, self.all = asyncio.new_event_loop(), []
        self.thread = threading.Thread(target=self.loop.run_forever, daemon=True)
        self.thread.start()

    def add(self, ports, behind, shown, web):
        way = Way(self.loop, ports, behind, shown, web)
        way._do(way.open())
        self.all.append(way)
        return way

    def close(self):
        for way in self.all:
            way._do(way.close())
        self.loop.call_soon_threadsafe(self.loop.stop)
        self.thread.join(10)
        self.loop.close()
