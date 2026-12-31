# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Drive one Flutter web client over the Chrome DevTools Protocol.

Flutter paints to a canvas, so the app is unreachable from a script until its
accessibility tree is on; clicking the placeholder Flutter leaves in the DOM
turns every widget into an <flt-semantics> element with a real bounding box.
That is what makes this label-driven rather than pixel-driven, and so survives
a layout change.

Split out of the scenarios that use it, which live in e2e_*.py beside this.
"""
import base64
import json
import re
import os
import tempfile
import time

import e2e_api
import e2e_evidence
import e2e_input
import e2e_js
import e2e_labels as L
from e2e_client_input import _DEFAULT_MIME, _MOUSE, PageInputMixin  # noqa: F401

TIMEOUT = 90
# How long the tree must hold still, and the least wait before looking, in [Client.settle].
SETTLE_QUIET = 0.4
SETTLE_FLOOR = 0.3
FIXED_SETTLE = bool(os.environ.get("E2E_FIXED_SETTLE"))
# How often a wait re-reads the tree; a poll is one cheap script, so a short one costs nothing.
POLL_SECONDS = 0.25
_KEY = "Input.dispatchKeyEvent"
_shots_dir = None
# Enough to carry a launch's worth of failures without holding a whole run.
LOG_LINES = 200
# The error an uncaught `!` on web prints; kept the moment it appears, since it is rare.
NULL_CHECK = "Null check operator"
# Every http(s) URL any browser requested; a reload resets the page's own timing buffer, this survives.
REQUEST_URLS = set()
# The same URLs in the order they were requested, repeats included: a retry of one URL is invisible in the set.
REQUEST_LOG = []


def shots_dir():
    """Where screenshots and console logs go, created on first use.

    A private directory when E2E_SHOTS is unset, rather than a guessable
    shared one; resolved lazily so importing this module leaves nothing behind.
    """
    global _shots_dir
    if _shots_dir is None:
        _shots_dir = os.environ.get("E2E_SHOTS") or tempfile.mkdtemp(prefix="e2e-")
    os.makedirs(_shots_dir, mode=0o700, exist_ok=True)
    return _shots_dir


class Client(PageInputMixin):
    """One browser, addressed over the Chrome DevTools Protocol."""

    def __init__(self, name, port, target=None):
        self.name = name
        self.port = port
        self.target = target
        self._ws = None
        self._id = 0
        self._log = []
        self._null_check_kept = False
        self.paused_requests = []
        self.credentials = None
        e2e_evidence.track(self)

    def _connect(self):
        from websocket import create_connection

        targets = json.load(e2e_api.urlopen(
            f"http://127.0.0.1:{self.port}/json/list"))
        page = next(t for t in targets if t["type"] == "page"
                    and self.target in (None, t["id"]))
        self._ws = create_connection(page["webSocketDebuggerUrl"],
                                     suppress_origin=True, timeout=30)
        for domain in ("Log", "Runtime", "Page"):
            self.send(f"{domain}.enable")
        # Response bodies are never read, so keep Chrome from holding them for us.
        self.send("Network.enable", {"maxTotalBufferSize": 1_000_000,
                                     "maxResourceBufferSize": 100_000})

    def _next_id(self):
        self._id += 1
        return self._id

    def send(self, method, params=None):
        if self._ws is None:
            self._connect()
        sent = self._next_id()
        self._ws.send(json.dumps({"id": sent, "method": method,
                                  "params": params or {}}))
        while True:
            msg = json.loads(self._recv(method))
            if msg.get("id") == sent:
                return msg
            self._note(msg)

    def _recv(self, method):
        try:
            return self._ws.recv()
        except Exception as err:
            raise e2e_evidence.browser_dead(self, method, err) from err

    def _note(self, msg):
        """Keep whatever the browser said, for the moment a scenario gives up.

        A missing runtime asset is the case this exists for: the fetch fails,
        the app renders one generic sentence, and from the harness the only
        symptom is a label that never appears. The 404 lands here and nowhere
        else, so a failed run says what went wrong rather than only where.
        """
        method = msg.get("method")
        params = msg.get("params") or {}
        if method == "Page.javascriptDialogOpening":
            # A beforeunload prompt freezes every command until it is answered; leaving is what the scenario asked for.
            self._ws.send(json.dumps({"id": self._next_id(), "method": "Page.handleJavaScriptDialog",
                                      "params": {"accept": True}}))
            return
        if method == "Fetch.requestPaused":
            self.paused_requests.append(params)
            return
        if method == "Network.requestWillBeSent":
            url = (params.get("request") or {}).get("url") or ""
            if url.startswith(("http://", "https://")):
                REQUEST_URLS.add(url)
                REQUEST_LOG.append(url)
            return
        if method == "Network.webSocketCreated":
            url = params.get("url") or ""
            if url.startswith(("ws://", "wss://")):
                REQUEST_URLS.add("http" + url[2:])
            return
        if method == "Log.entryAdded":
            entry = params.get("entry") or {}
            line = " ".join(str(entry.get(k) or "")
                            for k in ("level", "text", "url")).strip()
        elif method == "Runtime.consoleAPICalled":
            args = " ".join(str(a.get("value", a.get("description", "")))
                            for a in params.get("args") or [])
            line = f"{params.get('type')} {args}".strip()
        elif method == "Runtime.exceptionThrown":
            detail = params.get("exceptionDetails") or {}
            body = (detail.get("exception") or {}).get("description")
            line = f"uncaught {body or detail.get('text')}"
        else:
            return
        self._log.append(line)
        del self._log[:-LOG_LINES]
        if NULL_CHECK in line and not self._null_check_kept:
            self._null_check_kept = True
            self._write_log("null-check")

    def _write_log(self, tag):
        if not self._log:
            return
        path = os.path.join(shots_dir(), f"{self.name}-{tag}.log")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("\n".join(self._log) + "\n")
        print(f"    console {path}")

    def allow_clipboard(self):
        """Grants clipboard access until read_clipboard, which undoes it.

        The grant drops every permission it does not list, the microphone included (docs/e2e.md).
        """
        self.send("Browser.grantPermissions",
                  {"permissions": ["clipboardReadWrite", "clipboardSanitizedWrite"]})

    def read_clipboard(self):
        """The clipboard text, with the permissions back at Chrome's own state."""
        try:
            got = self.send("Runtime.evaluate", {
                "expression": "navigator.clipboard.readText()",
                "awaitPromise": True, "returnByValue": True})
        finally:
            self.send("Browser.resetPermissions")
        return got.get("result", {}).get("result", {}).get("value") or ""

    def ev(self, expr):
        r = self.send("Runtime.evaluate",
                      {"expression": expr, "returnByValue": True})
        thrown = r.get("result", {}).get("exceptionDetails")
        if thrown:
            detail = (thrown.get("exception") or {}).get("description")
            raise AssertionError(
                f"{self.name}: the injected script threw: "
                f"{detail or thrown.get('text')}")
        return r.get("result", {}).get("result", {}).get("value")

    def enable_semantics(self):
        """Turns on the accessibility tree once the app has booted; booting gets its
        own budget so a slow runner's first load cannot spend this one."""
        self._wait_for_boot()
        for _ in range(20):
            if (self.ev("document.querySelectorAll('flt-semantics').length") or 0) > 0:
                return
            self.ev("(function(){var p=document.querySelector("
                    "'flt-semantics-placeholder');if(p){p.click();}})()")
            time.sleep(2)
        self.shot("no-accessibility-tree")
        raise AssertionError(f"{self.name}: accessibility tree never came up")

    def _wait_for_boot(self, timeout=90):
        deadline = time.time() + timeout
        reload_at = time.time() + timeout / 2
        while time.time() < deadline:
            if self.ev("document.querySelector('flutter-view, flt-glass-pane') !== null"):
                return
            if reload_at and time.time() > reload_at:
                # A bootstrap asset that failed to load (seen once for canvaskit) never retries itself.
                reload_at = 0
                self.send("Page.reload", {})
            time.sleep(0.25)
        self.shot("app-never-booted")
        raise AssertionError(f"{self.name}: the app never booted within {timeout}s")

    def go_away(self):
        """Navigates to a blank page, which closes the app's socket.

        Returns the app's own URL so [come_back] can restore it, rather than
        needing the web origin plumbed in from the runner.

        This is how "the client was away" is expressed. It is not a kill: the
        browser profile and so drift's IndexedDB survive, which is the whole
        point - the local cache and its cursors are still there to be wrong.
        """
        home = self.ev("location.href")
        self.send("Page.navigate", {"url": "about:blank"})
        time.sleep(2)
        return home

    def come_back(self, home):
        """Reloads the app and waits for the accessibility tree again.

        Semantics are per document, so the placeholder has to be clicked once
        more; without this every later `find` sees an empty tree and the
        failure reads as a missing label rather than a missing handle.
        """
        self.send("Page.navigate", {"url": home})
        time.sleep(4)
        self.enable_semantics()
        self.sign_in_again_if_asked()

    def sign_in_again_if_asked(self, timeout=15):
        """A web page over plain http keeps no session (decision 0141), so a reload lands on sign-in.

        The local cache survives the reload, which is what the caller came back to test.
        """
        if self.credentials is None:
            return
        deadline = time.time() + timeout
        while time.time() < deadline:
            if self.find("Username"):
                username, password = self.credentials
                self.type_into("Username", username)
                self.type_into("Password", password)
                self.submit_sign_in(settle=1)
                self.wait_url("#/channels")
                return
            if self.find(L.TEXT_CHANNEL):
                return
            time.sleep(POLL_SECONDS)

    def go_offline(self, media=False):
        """Cuts the page's network under it without navigating away.

        A reload would leave the call and prove the deliberate-rejoin path
        again; this is the transport vanishing under a page that never moved.
        Offline alone stops HTTP and WebSocket; [media] loses WebRTC's packets too,
        for connections opened after [arm_media_cut].
        """
        self.send("Network.enable")
        self.send("Network.emulateNetworkConditions", {
            "offline": True, "latency": 0,
            "downloadThroughput": -1, "uploadThroughput": -1})
        if media:
            self._media_rule(offline=True, loss=100)

    def arm_media_cut(self):
        """Chrome shapes only the WebRTC sockets opened under a rule, so one goes in before the join."""
        self.send("Network.enable")
        self._media_rule(offline=False, loss=0.001)

    def go_online(self):
        self.send("Network.emulateNetworkConditions", {
            "offline": False, "latency": 0,
            "downloadThroughput": -1, "uploadThroughput": -1})
        self.send("Network.emulateNetworkConditionsByRule",
                  {"offline": False, "matchedNetworkConditions": []})

    def _media_rule(self, offline, loss):
        reply = self.send("Network.emulateNetworkConditionsByRule", {
            "offline": offline, "matchedNetworkConditions": [{
                "urlPattern": "", "latency": 0, "downloadThroughput": -1,
                "uploadThroughput": -1, "packetLoss": loss}]})
        assert "error" not in reply, f"Chrome refused the media rule: {reply['error']}"

    def nodes(self):
        """Every leaf widget on screen, plus the fields.

        A text field's accessible name lands on the <input> Flutter creates for
        it, not on the wrapping semantics node, so both have to be collected or
        every field on every screen looks unlabelled.
        """
        raw = self.ev(e2e_js.NODES)
        return json.loads(raw or "[]")

    def submit_sign_in(self, settle=1):
        """Presses the sign-in form's button: "Continue" on a Space first met this run."""
        self.click("Continue" if self.find("Continue") else "Sign in", settle=settle)

    def find(self, label, field=None, exact=False):
        """The first node whose label holds `label` (a string, or a compiled pattern it matches),
        or with `exact` starts with the string as a whole word (a short label like "Pan" sits inside "Expand")."""
        for n in self.nodes():
            if field is not None and n.get("field") != field:
                continue
            text = n["t"].lower()
            if exact:
                if re.match(rf"{re.escape(label.lower())}(?![a-z])", text):
                    return n
            elif L.holds(text, label):
                return n
        return None

    def wait_for(self, label, timeout=TIMEOUT, field=None, exact=False):
        deadline = time.time() + timeout
        while time.time() < deadline:
            n = self.find(label, field=field, exact=exact)
            if n:
                return n
            time.sleep(POLL_SECONDS)
        named = L.shown(label)
        self.shot(f"missing-{re.sub(r'[^A-Za-z0-9]+', '-', named[:20])}")
        print(f"  {self.name}: elements holding {named!r}: {self.ev(e2e_js.holders(named))}")
        raise AssertionError(f"{self.name}: never saw {named!r}")

    def never_shows(self, label, seconds):
        """Fails if `label` shows at any sample over `seconds`: one look passes what appears a moment late."""
        deadline = time.time() + seconds
        while time.time() < deadline:
            if self.find(label):
                named = L.shown(label)
                self.shot(f"unwanted-{re.sub(r'[^A-Za-z0-9]+', '-', named[:20])}")
                raise AssertionError(f"{self.name}: {named!r} showed")
            time.sleep(POLL_SECONDS)

    def wheel_until(self, anchor, target, step=300, tries=8):
        """Scrolls the pane under `anchor` until `target` is inside the window.

        A settings pane keeps semantics for rows below the fold, so being found
        is not being reachable: a tap at an off-screen row lands on whatever
        sits there instead.
        """
        at = self.wait_for(anchor)
        height = self.ev("window.innerHeight")
        # The anchor can sit below the fold too, so wheel over the visible part of its pane.
        y = min(at["y"], height * 0.6)
        for _ in range(tries):
            n = self.find(target)
            if n and 0 < n["y"] < height - 40:
                return n
            self.send("Input.dispatchMouseEvent",
                      {"type": "mouseWheel", "x": at["x"], "y": y,
                       "deltaX": 0, "deltaY": step})
            time.sleep(0.8)
        self.shot(f"unreachable-{target[:20].replace(' ', '-')}")
        raise AssertionError(f"{self.name}: never scrolled {target!r} into view")

    def tap(self, x, y):
        for kind in ("mousePressed", "mouseReleased"):
            self.send(_MOUSE,
                      {"type": kind, "x": x, "y": y, "button": "left",
                       "clickCount": 1})
            time.sleep(0.06)

    def click(self, label, settle=1.5, fixed=False, exact=False, row_of=None):
        """Activate a widget the way a screen reader would.

        Dispatching a mouse event at the widget's coordinates hits whatever
        Flutter has layered over the canvas there and silently does nothing on
        some screens; clicking the semantics element itself is what the
        framework listens for. `exact` is [find]'s, for a label inside its opposite.
        `row_of` keeps it to nodes level with that label's, for a name two things share.
        """
        self.wait_for(label, exact=exact)
        row = json.dumps(row_of.lower() if row_of else None)
        hit = self.ev(e2e_js.click(json.dumps(label.lower()), exact, row))
        if not hit and row_of:
            self.shot(f"missing-{label[:20].replace(' ', '-')}")
            raise AssertionError(f"{self.name}: no {label!r} level with {row_of!r}")
        if not hit:
            n = self.wait_for(label, exact=exact)
            self.tap(n["x"], n["y"])
        self.settle(settle, fixed=fixed)

    def settle(self, seconds, quiet=SETTLE_QUIET, floor=SETTLE_FLOOR, fixed=False):
        """Waits for the screen to stop changing, for at most [seconds].

        A fixed pause is the worst case every time; the tree going quiet is
        what the pause was standing in for. Always waits [floor] for a
        round trip to start redrawing, then until the tree has held still for
        [quiet]. [fixed] sleeps the whole [seconds], for a pause that is
        waiting on something the tree never shows (a video track winding down);
        E2E_FIXED_SETTLE=1 does that everywhere.
        """
        if fixed or FIXED_SETTLE or seconds <= floor:
            time.sleep(seconds)
            return
        began = time.time()
        time.sleep(floor)
        last, since = None, time.time()
        while time.time() - began < seconds:
            now = self.ev(e2e_js.SIGNATURE)
            if now != last:
                last, since = now, time.time()
            elif time.time() - since >= quiet:
                return
            time.sleep(0.1)

    def type_into(self, label, text):
        """Focus the field's own element rather than clicking where it looks.

        A click lands on whatever is topmost at that point, which on a dialog is
        sometimes the barrier; focusing the input Flutter already made cannot
        miss. Flutter only builds that input for the field holding focus, so a
        field that has never held it is clicked once to bring it into being.
        """
        if not self.find(label, field=True):
            self.click(label, settle=1.0)
        self.wait_for(label, field=True)
        focused = self.ev(
            e2e_js.focus_field(json.dumps(label.lower())))
        if not focused:
            n = self.wait_for(label, field=True)
            self.tap(n["x"], n["y"])
        time.sleep(0.15)
        self.send("Input.insertText", {"text": text})
        time.sleep(0.15)

    def gestures(self, on):
        """Let real pointer events through to the canvas, or take them back.

        With the accessibility tree on, Flutter's semantics elements sit over
        the canvas and swallow pointer events, so a hover or a right-click
        reaches nothing. Labelled controls are still clicked through the tree;
        this is only for the affordances that have no label to click, which are
        the ones a mouse is the only way to reach.
        """
        value = "none" if on else ""
        self.ev(e2e_js.set_gestures(json.dumps(value)))
        time.sleep(0.2)

    def dismiss_overlay(self, settle=0.4):
        """Escape, to close whatever modal the last scenario left open.

        A no-op with nothing open, which is why it is sent unconditionally
        rather than after looking for one: a barrier that is already gone
        cannot be detected any more cheaply than pressing the key.
        """
        for kind in ("keyDown", "keyUp"):
            self.send(_KEY, {"type": kind, "key": "Escape", "code": "Escape",
                             "windowsVirtualKeyCode": 27,
                             "nativeVirtualKeyCode": 27})
        time.sleep(settle)

    def press_ctrl_enter(self, settle=1.0):
        """Ctrl+Enter, which commits a note typed in place."""
        e2e_input.press(self, "Enter", ctrl=True)
        time.sleep(settle)

    def hover(self, x, y, settle=1.2):
        self.send(_MOUSE,
                  {"type": "mouseMoved", "x": x, "y": y})
        time.sleep(settle)

    def mouse_click(self, x, y, button="left", hold=0.06):
        for kind in ("mousePressed", "mouseReleased"):
            self.send(_MOUSE,
                      {"type": kind, "x": x, "y": y, "button": button,
                       "clickCount": 1})
            time.sleep(hold)
        self.settle(1.0)

    def wait_url(self, fragment, timeout=TIMEOUT):
        deadline = time.time() + timeout
        while time.time() < deadline:
            if fragment in (self.ev("location.href") or ""):
                return
            time.sleep(POLL_SECONDS)
        self.shot(f"stuck-at{fragment.replace('/', '-')}")
        raise AssertionError(
            f"{self.name}: never reached {fragment!r}, still at "
            f"{self.ev('location.href')}")

    def shot(self, tag):
        r = self.send("Page.captureScreenshot", {"format": "png"})
        self._write_log(tag)
        data = (r.get("result", {}).get("result", {}).get("data")
                or r.get("result", {}).get("data"))
        if not data:
            return
        path = os.path.join(shots_dir(), f"{self.name}-{tag}.png")
        with open(path, "wb") as fh:
            fh.write(base64.b64decode(data))
        print(f"    shot {path}")



