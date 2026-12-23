# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the browsers were doing when one stopped answering, saved beside the screenshots.

Collected where [BrowserDead] is raised, because a scenario's own browser is
stopped while that error unwinds. See docs/e2e.md.
"""
import contextlib
import glob
import json
import os
import re
import threading
import time
import weakref

import e2e_api
from e2e_abort import BrowserDead

FOLDER = "browser-dead"
BUDGET = 20
SAMPLE_SECONDS = 2
_LOG_BYTES = 200_000
_DRAIN_SECONDS = 1
_CLIENTS = weakref.WeakSet()
_collected = False

_SECRET_NAMES = r"(?:password|passwd|secret|token|ticket|api[_-]?key|invite_code|reset_code|cookie)"
_REDACTIONS = (
    (re.compile(r"(?i)(authorization[\"']?\s*[:=]).*"), r"\1 <redacted>"),
    (re.compile(r"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]{8,}"), r"\1 <redacted>"),
    (re.compile(r"\beyJ[\w-]+\.[\w-]+\.[\w-]+"), "<redacted>"),
    (re.compile(r"(\b[a-z][a-z0-9+.-]*://)[^/\s\"'@]+@"), r"\1<redacted>@"),
    (re.compile(r"(\b[a-z][a-z0-9+.-]*://[^\s\"'<>?]*\?)[^\s\"'<>]+"), r"\1<redacted>"),
    (re.compile(r"\?[\w.%-]+=[^\s\"'<>]*"), "?<redacted>"),
    (re.compile(rf"(?i)({_SECRET_NAMES}[\"']?\s*[:=]\s*[\"']?)[^\s\"'&,;}}]+"), r"\1<redacted>"),
)


def track(client):
    _CLIENTS.add(client)


def redact(text, known=()):
    for value in known:
        if value:
            text = text.replace(value, "<redacted>")
    for pattern, replacement in _REDACTIONS:
        text = pattern.sub(replacement, text)
    return text


def browser_dead(client, method, cause):
    """The error to raise for [client], after saving the evidence once per run."""
    global _collected
    error = BrowserDead(
        f"{client.name}'s browser stopped answering {method} ({type(cause).__name__}); "
        "it is hung or gone, so every scenario after this one would fail the same way")
    if not _collected:
        _collected = True
        # Whatever goes wrong here, the caller must still get the browser's own failure.
        with contextlib.suppress(Exception):
            from e2e_browsers import work_dir
            from e2e_client import shots_dir
            out = os.path.join(shots_dir(), FOLDER)
            collect(client, list(_CLIENTS), out, work_dir())
            print(f"    browser evidence in {out}")
    return error


def collect(dead, clients, out, work, budget=BUDGET):
    """Fills [out], giving up after [budget] seconds; a failed step is noted and the rest still run."""
    os.makedirs(out, mode=0o700, exist_ok=True)
    known = [c.credentials[1] for c in clients if c.credentials]
    known.append(os.environ.get("LIVEKIT_API_SECRET"))
    deadline = time.time() + budget

    def save(name, text):
        with open(os.path.join(out, name), "a", encoding="utf-8") as fh:
            fh.write(redact(text, known))

    steps = [("console", lambda: _consoles(dead, clients, save, deadline)),
             ("browser logs", lambda: _browser_logs(work, save)),
             ("targets", lambda: _targets(dead, save, deadline)),
             ("processes", lambda: _processes(dead, save, deadline))]

    def run():
        for label, step in steps:
            if time.time() >= deadline:
                return
            try:
                step()
            except Exception as err:
                save("errors.txt", f"{label}: {type(err).__name__}: {err}\n")

    worker = threading.Thread(target=run, daemon=True)
    worker.start()
    worker.join(budget)


def _consoles(dead, clients, save, deadline):
    for n, client in enumerate(sorted(clients, key=lambda c: (c.name, id(c)))):
        if client is not dead:
            with contextlib.suppress(Exception):
                _drain(client, min(deadline, time.time() + _DRAIN_SECONDS))
        # Two tabs can share a name, so the file is appended to under a heading.
        save(f"console-{client.name}.log",
             f"--- client {n} on :{client.port} ---\n" + "".join(f"{line}\n" for line in client._log))


def _drain(client, until):
    """Reads the events still queued on a socket nothing has read since its last command."""
    if client._ws is None:
        return
    client._ws.settimeout(0.2)
    while time.time() < until:
        client._note(json.loads(client._ws.recv()))


def _browser_logs(work, save):
    for path in glob.glob(os.path.join(work, "chrome-*.log")):
        with open(path, "rb") as fh:
            size = fh.seek(0, os.SEEK_END)
            fh.seek(max(0, size - _LOG_BYTES))
            tail = fh.read().decode("utf-8", "replace")
        if size > _LOG_BYTES:
            # A cut first line could hold half a secret that no pattern recognizes.
            tail = tail.partition("\n")[2]
        save(f"browser-{os.path.basename(path)[len('chrome-'):]}", tail)


def _targets(dead, save, deadline):
    timeout = max(0.1, min(3, deadline - time.time()))
    with e2e_api.urlopen(f"http://127.0.0.1:{dead.port}/json/list", timeout=timeout) as reply:
        targets = json.load(reply)
    kept = [{k: t.get(k) for k in ("id", "type", "title", "url")} for t in targets]
    save(f"targets-{dead.name}.json", json.dumps(kept, indent=1) + "\n")


def _read(path):
    try:
        with open(path, "rb") as fh:
            return fh.read().decode("utf-8", "replace")
    except OSError as err:
        return f"<{type(err).__name__}>"


def _stat(path):
    """(name, state, parent pid, cpu ticks) from a stat file, or None once it is gone."""
    text = _read(path)
    if ")" not in text:
        return None
    head, _, rest = text.rpartition(")")
    fields = rest.split()
    return head.partition("(")[2], fields[0], int(fields[1]), int(fields[11]) + int(fields[12])


def browser_processes(port):
    """The browser holding debugging [port] and every process under it."""
    flag = f"--remote-debugging-port={port}"
    children, roots = {}, []
    for entry in filter(str.isdigit, os.listdir("/proc")):
        stat = _stat(f"/proc/{entry}/stat")
        if stat is None:
            continue
        children.setdefault(stat[2], []).append(int(entry))
        # Chrome rewrites its argv into one space-joined string.
        if flag in re.split(r"[\0 ]+", _read(f"/proc/{entry}/cmdline")):
            roots.append(int(entry))
    found = []
    while roots:
        pid = roots.pop()
        if pid not in found:
            found.append(pid)
            roots += children.get(pid, [])
    return sorted(found)


def _sample(pids):
    """Every thread of [pids] as {(pid, tid): (name, state, parent, ticks)}."""
    seen = {}
    for pid in pids:
        with contextlib.suppress(OSError):
            for tid in os.listdir(f"/proc/{pid}/task"):
                stat = _stat(f"/proc/{pid}/task/{tid}/stat")
                if stat:
                    seen[pid, int(tid)] = stat
    return seen


def _kind(pid):
    found = re.search(r"--type=([\w-]+)", _read(f"/proc/{pid}/cmdline"))
    return found.group(1) if found else "browser"


def _processes(dead, save, deadline):
    pids = browser_processes(dead.port)
    if not pids:
        save(f"processes-{dead.name}.txt", f"no process holds :{dead.port}; the browser is gone\n")
        return
    before, began = _sample(pids), time.time()
    time.sleep(max(0, min(SAMPLE_SECONDS, deadline - began - 1)))
    after, took = _sample(pids), max(0.001, time.time() - began)
    hertz = os.sysconf("SC_CLK_TCK")

    def percent(key):
        return 100 * (after[key][3] - before.get(key, after[key])[3]) / hertz / took

    threads = {pid: sorted((k for k in after if k[0] == pid), key=percent, reverse=True) for pid in pids}
    totals = {pid: sum(map(percent, threads[pid])) for pid in pids}
    lines = [f"sampled over {took:.1f}s; renderers first, busiest at the top"]
    for pid in sorted(pids, key=lambda p: (_kind(p) != "renderer", -totals[p], p)):
        state = _stat(f"/proc/{pid}/stat")
        lines.append(f"\n{_kind(pid)} pid {pid} state {state[1] if state else 'gone'} "
                     f"cpu {totals[pid]:.0f}% threads {len(threads[pid])}")
        for key in threads[pid]:
            wchan = _read(f"/proc/{pid}/task/{key[1]}/wchan")
            lines.append(f"  tid {key[1]} {after[key][1]} {percent(key):5.1f}% {wchan:32} {after[key][0]}")
    save(f"processes-{dead.name}.txt", "\n".join(lines) + "\n")
