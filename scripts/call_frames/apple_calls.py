#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Encrypted calls of the app's own code on a rented Mac: probes on macOS and in the iPhone simulator, a private slim-m server and
LiveKit, and a judge (frames.py) that reads what the media server received. Lab only.

Usage: apple_calls.py mac|iphone <folder> [scene...]
<folder> holds livekit, slimm-server, mac/<ann|bob|cid>.app and, for the iPhone, simulator (the device's id); results go to <folder>/out.
"""
import base64
import contextlib
import functools
import http.server
import json
import os
import signal
import subprocess
import sys
import threading
import time
import traceback
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import frames  # noqa: E402
from cryptography.hazmat.primitives.ciphers.aead import AESGCM  # noqa: E402

SLIMM, WEB, LIVEKIT, SECRET = 29890, 29881, 29880, "call-frames-secret-of-at-least-32-chars"
BASE = f"http://127.0.0.1:{SLIMM}"
APP = "top.npcserver.slimm"
IPHONE_SETTINGS = "iphone.json"


def api(method, path, token=None, body=None):
    headers = {"content-type": "application/json", **({"authorization": f"Bearer {token}"} if token else {})}
    request = urllib.request.Request(BASE + path, method=method, headers=headers,
                                     data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.urlopen(request, timeout=20) as got:
            raw = got.read()
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"{method} {path}: {error.code} {error.read()[:300]}") from None
    return json.loads(raw) if raw else None


@contextlib.contextmanager
def program(command, env, log, ready, cwd):
    """A server of ours that runs until the block ends."""
    with open(log, "wb") as out:
        proc = subprocess.Popen(command, env={"PATH": os.environ["PATH"], "HOME": cwd, **env}, stdout=out, stderr=subprocess.STDOUT,
                                stdin=subprocess.DEVNULL, cwd=cwd)
        try:
            for _ in range(240):
                if proc.poll() is not None:
                    break
                with contextlib.suppress(OSError):
                    urllib.request.urlopen(ready, timeout=2).read()
                    break
                time.sleep(0.25)
            if proc.poll() is not None:
                with open(log, errors="replace") as said:
                    raise RuntimeError(f"{command[0]} ended:\n{said.read()[-2000:]}")
            yield
        finally:
            proc.terminate()
            # LiveKit waits for people whose app was stopped; what it recorded is already on the disk.
            try:
                proc.wait(5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(20)


def media_server(folder, work, lie):
    config = (f"port: {LIVEKIT}\nbind_addresses: ['127.0.0.1']\nlogging: {{level: info}}\nkeys: {{devkey: {SECRET}}}\n"
              f"rtc: {{tcp_port: {LIVEKIT + 2}, udp_port: {LIVEKIT + 3}, use_external_ip: false, enable_loopback_candidate: true}}\n")
    env = {"PROBE_DUMP": f"{work}/dump", "PROBE_LOSS": f"{work}/loss", **({"PROBE_LIE": "1"} if lie else {})}
    return program([f"{folder}/livekit", "--config-body", config], env, f"{work}/livekit.log", f"http://127.0.0.1:{LIVEKIT}", work)


def slimm_server(folder, work):
    data = f"{work}/server"
    os.makedirs(data)
    env = {"SLIMM_PORT": str(SLIMM), "SLIMM_DATABASE_PATH": f"{data}/slimm.db", "SLIMM_ATTACHMENTS_DIR": f"{data}/media", "SLIMM_LOG": "info",
           "SLIMM_LIVEKIT_URL": f"ws://127.0.0.1:{LIVEKIT}", "SLIMM_LIVEKIT_SERVICE_URL": f"http://127.0.0.1:{LIVEKIT}",
           "SLIMM_LIVEKIT_API_KEY": "devkey", "SLIMM_LIVEKIT_API_SECRET": SECRET, "SLIMM_LINK_PREVIEWS": "false",
           "SLIMM_ENCRYPTED_CALLS": "direct"}
    return program([f"{folder}/slimm-server"], env, f"{work}/slimm.log", f"{BASE}/version", data)


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


@contextlib.contextmanager
def web_host(folder):
    host = http.server.ThreadingHTTPServer(("127.0.0.1", WEB), functools.partial(Quiet, directory=folder))
    threading.Thread(target=host.serve_forever, daemon=True).start()
    try:
        yield
    finally:
        host.shutdown()
        host.server_close()


class Mac:
    """The probe as a Mac app. Each person has a copy with an id of its own, so that no two share a folder."""

    def __init__(self, who, folder, work, settings):
        self.who, self.folder, self.settings = who, folder, settings
        self.log, self.proc = f"{work}/{who}.log", None

    def command(self):
        return [f"{self.folder}/mac/{self.who}.app/Contents/MacOS/slimm_app"]

    def environment(self):
        return dict(os.environ)

    def start(self):
        with open(self.log, "wb") as out:
            self.proc = subprocess.Popen([*self.command(), *[f"--{k}={v}" for k, v in self.settings.items()]], env=self.environment(),
                                         stdout=out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)

    def is_running(self):
        return self.proc.poll() is None

    def stop(self):
        if self.proc is None:
            return
        for sign in (signal.SIGTERM, signal.SIGKILL):
            with contextlib.suppress(ProcessLookupError):
                os.killpg(self.proc.pid, sign)
            with contextlib.suppress(subprocess.TimeoutExpired):
                self.proc.wait(10)
                return

    @property
    def lines(self):
        found = []
        with contextlib.suppress(FileNotFoundError), open(self.log, errors="replace") as said:
            for line in said:
                if "PROBE {" in line:
                    with contextlib.suppress(ValueError):
                        found.append(json.loads(line[line.index("PROBE {") + 6:]))
        return found

    def wait(self, key, timeout=150):
        end = time.time() + timeout
        while time.time() < end and self.is_running():
            if any(key in line for line in self.lines):
                return
            time.sleep(0.5)
        with contextlib.suppress(FileNotFoundError), open(self.log, errors="replace") as said:
            raise RuntimeError(f"{self.who} never said {key!r} ({'runs' if self.is_running() else 'ended'}):\n{said.read()[-2500:]}")
        raise RuntimeError(f"{self.who} said nothing at all")


def simctl(*words, check=True):
    done = subprocess.run(["xcrun", "simctl", *words], capture_output=True, text=True, timeout=180)
    if check and done.returncode:
        raise RuntimeError(f"simctl {words[0]}: {done.stderr[-500:]}")
    return done.stdout.strip()


class Phone(Mac):
    """The probe in the iPhone simulator, installed before; its programs are ordinary processes of the Mac."""

    def start(self):
        with open(f"{self.folder}/simulator") as said:
            self.device = said.read().strip()
        simctl("terminate", self.device, APP, check=False)
        self.log = f"{simctl('get_app_container', self.device, APP, 'data')}/Documents/probe.log"
        with contextlib.suppress(FileNotFoundError):
            os.remove(self.log)
        with open(f"{self.folder}/web/{IPHONE_SETTINGS}", "w") as out:
            json.dump({**self.settings, "out": self.log}, out)
        self.pid = int(simctl("launch", self.device, APP).rsplit(":", 1)[1])

    def is_running(self):
        try:
            os.kill(self.pid, 0)
        except ProcessLookupError:
            return False
        except PermissionError:
            return True
        return True

    def stop(self):
        if hasattr(self, "device"):
            simctl("terminate", self.device, APP, check=False)


class Told(frames.Keys):
    """The keys the probes told, as 'person join slot'."""

    def __init__(self, clients):
        self.known, self.last = {}, None
        for client in clients:
            joins = 0
            for line in client.lines:
                joins += line.get("do") == "join"
                # The noise put over a used key, which the last frames of a call can be sealed with.
                if "noiseKey" in line:
                    self.add(f"{client.who} overwritten {len(self.known)}", line["noiseKey"])
                if "ownKey" in line:
                    self.add(f"{client.who} join{joins} {line['slot']}", line["ownKey"])

    def add(self, name, key):
        if name in self.known:
            raise RuntimeError(f"two keys called {name}")
        self.known[name] = AESGCM(frames.hkdf(base64.b64decode(key)))


_repeats = frames.repeats


def judged(work, clients):
    told = Told(clients)
    frames.Keys = lambda _: told

    def repeats(packets, primary):
        """Also a stream of repeats whose first copies the server never got: their number comes first."""
        if _repeats(packets, primary):
            return True
        firsts = [data for starts, data in (frames.vp8(p[4][2:]) for p in packets if len(p[4]) > 20) if starts and data]
        return bool(firsts) and sum(told.open(d, 3 if d[0] & 1 else 10) is not None for d in firsts) >= len(firsts) / 2

    frames.repeats = repeats
    return frames.report(f"{work}/dump", [])


def received(client, user, kind):
    """The growth of what [client] heard ("audio") or saw ("video") of [user], added over every stream they had."""
    key = "totalAudioEnergy" if kind == "audio" else "framesDecoded"
    best = {}
    for line in client.lines:
        if line.get("in") == kind and (line.get("from") or "").startswith(user):
            best[line.get("ssrc")] = max(best.get(line.get("ssrc"), 0), line.get(key) or 0)
    return sum(best.values())


A, B, C = "ann", "bob", "cid"
# (what each person does, seconds after everybody joined, who must be seen by whom, extras). Ann is the platform under test.
SCENES = {
    "pair": ({A: "0:join,3:camera,16:mute,19:unmute", B: "0:join,5:camera"}, 24, [(A, B), (B, A)], {}),
    "software-codec": ({A: "0:join,3:camera", B: "0:join"}, 14, [(A, B)], {"set": {"hardware": "off"}}),
    "screen": ({A: "0:join,3:madescreen", B: "0:join"}, 14, [(A, B)], {}),
    "real-share": ({A: "0:join,5:share,20:unshare", B: "0:join"}, 24, [(A, B)], {"set": {"shareaudio": "1"}, "only": "mac"}),
    "reconnect": ({A: "0:join,3:camera,14:resume,24:restart", B: "0:join,18:resume,30:restart"}, 40, [(A, B)], {}),
    "new-keys": ({A: "0:join,4:camera", B: "0:join", C: "0:join,12:leave,28:join"}, 44, [(A, B)], {}),
    "rejoin": ({A: "0:join,4:camera,14:leave,30:join,34:camera", B: "0:join", C: "0:join"}, 48, [(A, B)], {}),
    "loss": ({A: "0:join,3:camera", B: "0:join,3:camera"}, 40, [(A, B), (B, A)], {"loss": [(8, 10), (18, 30), (26, 100), (30, 0)]}),
    "server-lies": ({A: "0:join,3:camera", B: "0:join"}, 14, [(A, B)], {"lie": True}),
}


def call(name, platform, folder, kinds):
    does, seconds, sees, extra = SCENES[name]
    work = f"{folder}/out/{name}"
    os.makedirs(work)
    os.makedirs(f"{folder}/web", exist_ok=True)
    clients, who, invite = [], {}, {}
    with contextlib.ExitStack() as stack:
        stack.enter_context(media_server(folder, work, extra.get("lie")))
        stack.enter_context(slimm_server(folder, work))
        stack.enter_context(web_host(f"{folder}/web"))
        for person in ("admin", *does):
            who[person] = api("POST", "/auth/register", body={"username": person, "password": "correct horse battery", "device_name": "lab", **invite})
            invite = invite or {"invite_code": api("POST", "/invites", who[person]["access_token"], {})["code"]}
        token, others = who[A]["access_token"], [who[p]["user_id"] for p in does if p != A]
        place = api("POST", "/dms/groups", token, {"user_ids": others}) if len(others) > 1 else api("POST", f"/dms/{others[0]}", token, {})
        for person, steps in does.items():
            settings = {"server": BASE, "user": person, "password": "correct horse battery", "channel": place["channel_id"], "do": steps,
                        **(extra.get("set", {}) if person == A else {})}
            client = kinds[platform if person == A else "other"](person, folder, work, settings)
            stack.callback(client.stop)
            clients.append(client)
            client.start()
            client.wait("joined")
        begin = time.time()
        for at, percent in extra.get("loss", []):
            time.sleep(max(0, begin + at - time.time()))
            with open(f"{work}/loss", "w") as out:
                out.write(str(percent))
        time.sleep(max(0, begin + seconds - time.time()))
        ended = [c.who for c in clients if not c.is_running()]
        if sys.platform == "darwin":
            subprocess.run(["screencapture", "-x", f"{work}/screen.png"], check=False, timeout=30)
        for client in clients:
            # The iPhone's file lies in its own folder; what the evidence keeps is a copy.
            with open(f"{work}/{client.who}.lines", "w") as out:
                out.writelines(json.dumps(line) + "\n" for line in client.lines)
    found = judged(work, clients)
    return found, verdict(found, clients, who, does, sees, ended, extra)


def verdict(found, clients, who, does, sees, ended, extra):
    wrong = frames.verdict(found)
    if extra.get("loss"):
        # Frames of which a part never arrived cannot be put together; that is the scene, not a fault.
        wrong = [w for w in wrong if "could not be read" not in w]
    sealed = {(name.split()[0], row["codec"].split("/")[0]) for row in found["streams"] if row["sealed"] for name in row["keys"]}
    by_name = {c.who: c for c in clients}
    wrong += [f"{person} ended by itself" for person in ended]
    wrong += [f"no sealed sound came from {person}" for person in does if (person, "audio") not in sealed]
    wrong += [f"no sealed picture came from {person}" for person, _ in sees if (person, "video") not in sealed]
    for person, viewer in sees:
        user = who[person]["user_id"]
        if received(by_name[viewer], user, "audio") <= 1e-6:
            wrong.append(f"{viewer} heard nothing of {person}")
        if received(by_name[viewer], user, "video") < 30:
            wrong.append(f"{viewer} saw fewer than 30 pictures of {person}")
    return wrong


def told_of(client, names):
    """What this person's app said in a line: steps, faults, and false alarms about the list of people."""
    said = []
    lines = client.lines
    begin = next((line["t"] for line in lines if "do" in line), 0)
    for line in lines:
        at = round(line["t"] - begin, 1)
        if "do" in line:
            said.append(f"[{at} {line['do']}]")
        if "phase" in line:
            more = [f"{k}={[names.get(x, x) for x in line[k]]}" for k in ("cannot", "differ", "keptOut") if line[k]]
            said.append(" ".join([f"{at} {line['phase']}", *more, *([line["reason"]] if line["reason"] else [])]))
        if "failed" in line or "error" in line:
            said.append(f"{at} ERROR {line.get('failed', '')} {str(line.get('error'))[:200]}")
    return "; ".join(said)


def main(platform, folder, wanted, kinds):
    folder = os.path.abspath(folder)
    rows, bad = [], 0
    for name in wanted or SCENES:
        if SCENES[name][3].get("only", platform) != platform:
            continue
        print(f"== {name}", flush=True)
        try:
            found, wrong = call(name, platform, folder, kinds)
            streams = [f"{r['codec']}: {r['sealed']} sealed, {r['clear']} readable, {len(r['keys'])} keys" for r in found["streams"]
                       if any(k.startswith(A) for k in r["keys"]) or r["clear"]]
        except Exception as error:  # A scene that cannot run must not keep the others from running.
            traceback.print_exc()
            wrong, streams = [f"could not run: {str(error).splitlines()[0][:300]}"], []
        for person in SCENES[name][0]:
            with contextlib.suppress(FileNotFoundError), open(f"{folder}/out/{name}/{person}.lines") as said:
                saved = type("Saved", (), {"lines": [json.loads(line) for line in said]})
                print("  ", person, told_of(saved, {}))
        print("  ", "\n   ".join(streams), "\n   VERDICT", "; ".join(wrong) or "every frame encrypted", flush=True)
        bad += bool(wrong)
        rows.append(f"| {platform} | {name} | {'<br>'.join(streams) or '-'} | {'<br>'.join(wrong) or 'every frame encrypted'} |")
    table = "\n".join(["| Platform | Scene | What the media server got from it | Result |", "| --- | --- | --- | --- |", *rows])
    with open(os.environ.get("GITHUB_STEP_SUMMARY", f"{folder}/out/summary.txt"), "a") as out:
        out.write(table + "\n")
    print(table)
    return bad


if __name__ == "__main__":
    sys.exit(bool(main(sys.argv[1], sys.argv[2], sys.argv[3:], {"mac": Mac, "iphone": Phone, "other": Mac})))
