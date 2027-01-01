#!/usr/bin/env python3
"""A made-up host for a dev server, and a made-up Space for a host. Standard library only.

  pretend-host.py host  <port> <space url>   answers /v1/spaces/<id>/..., as the host of a Space does
  pretend-host.py space <port>               answers /version and /hosted/..., as a Space does
  pretend-host.py ask <url> <word> [json]    asks one side as the other one; the word is from_space or from_host

The state of the host goes on by itself: a trip to Discord ends at once with the owner of the server.
POST /pretend {"state": "<name in host_line.json>"} puts it anywhere, {"reset": "waits"} does it for the Space.
"""
import copy
import hmac
import json
import pathlib
import sys
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EXAMPLES = json.loads((pathlib.Path(__file__).parent.parent / "crates/slimm-server/tests/fixtures/host_line.json").read_text())
KEY, STATES = EXAMPLES["key"], EXAMPLES["states"]
REFUSED = {"nothing": "not_now", "asked": "needs_owner", "refused": "not_now"}


def ask(url, word, body=None, method=None):
    # From the host two headers, as an older server reads the first one only.
    names = {"slimm-host": word} if word == KEY["from_host"] else {"authorization": f"Bearer {word}"}
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data, {"content-type": "application/json", **names}, method=method)
    try:
        with urllib.request.urlopen(request, timeout=10) as answer:
            status, text = answer.status, answer.read()
    except urllib.error.HTTPError as error:
        status, text = error.code, error.read()
    return status, json.loads(text) if text else None


class Side(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def say(self, status, body=None):
        text = b"" if body is None else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(text)))
        self.end_headers()
        self.wfile.write(text)

    def is_known(self):
        shown, wanted = self.shown()
        return hmac.compare_digest(shown.encode(), wanted.encode())

    def handle_any(self):
        length = int(self.headers.get("content-length") or 0)
        body = json.loads(self.rfile.read(length) or b"{}")
        path = self.path.split("?")[0]
        if path == "/pretend":
            self.server.put(body)
            return self.say(204)
        if path == "/version" or self.is_known():
            return self.say(*self.server.answer(self.command, path, body))
        return self.say(401, {"error": "that key is not known"})

    do_GET = do_POST = do_DELETE = handle_any


class HostSide(Side):
    def shown(self):
        return self.headers.get("authorization", "").removeprefix("Bearer "), KEY["from_space"]


class SpaceSide(Side):
    def shown(self):
        return self.headers.get("slimm-host", ""), KEY["from_host"]


class Host(ThreadingHTTPServer):
    def __init__(self, port, space):
        super().__init__(("127.0.0.1", port), HostSide)
        self.space, self.name = space.rstrip("/"), "nothing"
        self.now = copy.deepcopy(STATES["nothing"])
        self.kept = {}

    def put(self, body):
        self.name = body["state"]
        self.now = copy.deepcopy(STATES[self.name])

    def answer(self, _method, path, body):
        what = path.rsplit("/", 1)[-1]
        if not body.get("owner"):
            return 400, {"error": "no owner"}
        if what == "state":
            return self.state()
        if what == "page":
            return 200, {"url": "https://start.example/in#word=made-up-word", "seconds": 60}
        if what == "trip":
            self.put({"state": "counted" if body["for"] == "bring" else self.name})
            if body["for"] == "way_back":
                self.now["came"] = {"name": "maya", "which": "a-made-up-word"}
            if body["for"] == "post":
                self.now["post"] = {"state": "posted", "url": "https://discord.example/channels/5000/1/2"}
            return 200, {"url": "https://discord.example/oauth2/authorize?state=made-up"}
        if what == "server":
            self.put({"state": "counted"})
        elif what == "let-go":
            self.put({"state": "nothing"})
        elif what == "ask":
            self.now["ask"] = copy.deepcopy(STATES["link_first"]["ask"]) if body["is_on"] else None
        elif what == "start":
            if self.name in REFUSED:
                return 409, {"error": "Not now.", "code": REFUSED[self.name]}
            wish = {"guild_id": "5000", "guild_name": "Harbour Hikers", "owner_id": "1", "agreed_at": int(time.time() * 1000),
                    "space": self.space, "files": body["files"]}
            ask(f"{self.space}/hosted/move", KEY["from_host"], wish)
            self.put({"state": "copying"})
        elif what == "me":
            if not self.now["came"] or body.get("which") != self.now["came"]["which"]:
                return 409, {"error": "Nobody came back from Discord.", "code": "not_now"}
            self.now["came"] = None
            if not body["is_me"]:
                return self.state()
            self.now["way_back"] = {"since": int(time.time() * 1000), "opens_page": True}
            return 200, {**self.now, "person": EXAMPLES["person"]}
        elif what == "forget":
            self.now["way_back"] = None
        elif what != "look":
            return 404, {"error": "nothing here"}
        return self.state()

    def state(self):
        if self.name == "copying":
            _, said = ask(f"{self.space}/hosted/move", KEY["from_host"])
            if said and (said.get("import") or {}).get("state") == "done":
                self.put({"state": "done"})
        return 200, self.now


class Space(ThreadingHTTPServer):
    def __init__(self, port):
        super().__init__(("127.0.0.1", port), SpaceSide)
        self.copy, self.reset, self.asked = None, "code", 0

    def put(self, body):
        self.reset = body.get("reset", self.reset)

    def answer(self, method, path, _body):
        if path == "/version":
            return 200, {"name": "slim-m", "claimed": True, "managed": True, "read_only": False}
        if path == "/hosted/owner-reset":
            return 200, EXAMPLES["reset"][self.reset]
        if path == "/hosted/second-step-off":
            return 204, None
        if path == "/hosted/move/invite":
            return 201, {"code": "Abc123xyz"}
        if path == "/hosted/move/pause":
            self.copy = "paused"
        elif path == "/hosted/move" and method == "POST":
            self.copy, self.asked = "running", 0
        elif path == "/hosted/move" and method == "DELETE":
            self.copy = "cancelled"
        elif path != "/hosted/move":
            return 404, {"error": "nothing here"}
        elif self.copy == "running":
            self.asked += 1
            self.copy = "done" if self.asked > 2 else "running"
        copied = self.copy and {"state": self.copy, "phase": "messages", "guild_id": "5000", "progress": {}}
        return 200, {"claimed": True, "import": copied, "helpers": [], "bots": [], "file_bytes": 0}


def main(what, *rest):
    if what == "ask":
        url, word, *body = rest
        status, said = ask(url, KEY[word], json.loads(body[0]) if body else None)
        print(status, json.dumps(said))
    elif what == "host":
        Host(int(rest[0]), rest[1]).serve_forever()
    else:
        Space(int(rest[0])).serve_forever()


if __name__ == "__main__":
    main(*sys.argv[1:])
