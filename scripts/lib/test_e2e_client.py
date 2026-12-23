# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""e2e_client's import-time behaviour and how it reads a script's result."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import e2e_client  # noqa: E402
from e2e_abort import BrowserDead  # noqa: E402


class ImportHasNoSideEffectsTest(unittest.TestCase):
    def test_importing_the_harness_creates_no_temp_directories(self):
        env = {k: v for k, v in os.environ.items()
               if k not in ("E2E_SHOTS", "E2E_FIXTURES")}
        with tempfile.TemporaryDirectory() as tmp:
            env["TMPDIR"] = tmp
            subprocess.run(
                [sys.executable, "-I", "-c",
                 f"import sys; sys.path.insert(0, {str(HERE)!r}); "
                 "import e2e_client, e2e_run"],
                env=env, check=True)
            self.assertEqual(os.listdir(tmp), [])


class ScriptedClient(e2e_client.Client):
    def __init__(self, reply):
        super().__init__("t", 0)
        self.reply = reply
        self.taps = []

    def send(self, method, params=None):
        return self.reply

    def tap(self, x, y):
        self.taps.append((x, y))


class PressCtrlEnterTest(unittest.TestCase):
    def test_control_is_pressed_as_a_key_around_enter(self):
        sent = []
        client = ScriptedClient(None)
        client.send = lambda method, params=None: sent.append((params["type"], params["key"]))
        with mock.patch.object(e2e_client.time, "sleep"):
            client.press_ctrl_enter()
        self.assertEqual(sent, [("keyDown", "Control"), ("keyDown", "Enter"),
                                ("keyUp", "Enter"), ("keyUp", "Control")])


class NeverShowsTest(unittest.TestCase):
    def client(self, samples):
        c = ScriptedClient({})
        seq = iter(samples)
        c.nodes = lambda: next(seq, [])
        c.shot = lambda tag: None
        return c

    def test_a_label_that_shows_late_fails(self):
        c = self.client([[], [], [{"t": "Rejoin the call?"}]])
        with mock.patch.object(e2e_client.time, "sleep"):
            with self.assertRaisesRegex(AssertionError, "showed"):
                c.never_shows("Rejoin the call?", seconds=5)

    def test_a_label_that_never_shows_passes(self):
        c = self.client([])
        c.never_shows("Rejoin the call?", seconds=0.3)


class EvTest(unittest.TestCase):
    THREW = {"id": 1, "result": {"exceptionDetails": {
        "text": "Uncaught",
        "exception": {"description": "ReferenceError: nope is not defined"}}}}

    def test_ev_returns_the_value(self):
        c = ScriptedClient({"id": 1, "result": {"result": {"value": 7}}})
        self.assertEqual(c.ev("1+6"), 7)

    def test_ev_raises_when_the_script_threw(self):
        c = ScriptedClient(self.THREW)
        with self.assertRaisesRegex(AssertionError, "ReferenceError"):
            c.ev("nope")

    def test_click_does_not_fall_back_to_a_tap_when_the_script_threw(self):
        c = ScriptedClient(self.THREW)
        c.wait_for = lambda label, **kw: {"x": 1, "y": 2}
        with self.assertRaises(AssertionError):
            c.click("Send", settle=0)
        self.assertEqual(c.taps, [])


class ExactClickTest(unittest.TestCase):
    """`Mute` sits inside `Unmute`, so a loose click on a closed microphone opened it."""

    def test_a_whole_word_label_is_not_found_inside_its_opposite(self):
        c = ScriptedClient(None)
        c.nodes = lambda: [{"t": "Unmute", "x": 1, "y": 2, "field": False}]
        self.assertIsNotNone(c.find("Mute"))
        self.assertIsNone(c.find("Mute", exact=True))

    def test_click_hands_exact_to_the_wait_and_to_the_script(self):
        waits, scripts = [], []
        c = ScriptedClient(None)
        c.wait_for = lambda label, **kw: waits.append(kw) or {"x": 1, "y": 2}
        c.ev = lambda expr: scripts.append(expr) or True
        c.settle = lambda *args, **kw: None

        c.click("Mute", exact=True)
        c.click("Mute")

        self.assertEqual(waits, [{"exact": True}, {"exact": False}])
        self.assertIn("var exact=true;", scripts[0])
        self.assertIn("var exact=false;", scripts[1])


class NetworkEventsTest(unittest.TestCase):
    def setUp(self):
        self.addCleanup(e2e_client.REQUEST_URLS.clear)

    def sent(self, url):
        return {"method": "Network.requestWillBeSent",
                "params": {"request": {"url": url}}}

    def test_every_request_the_page_makes_is_kept_across_clients(self):
        e2e_client.Client("a", 0)._note(self.sent("http://localhost:8095/me"))
        e2e_client.Client("b", 0)._note(self.sent("http://localhost:8095/channels"))
        self.assertEqual(e2e_client.REQUEST_URLS,
                         {"http://localhost:8095/me", "http://localhost:8095/channels"})

    def test_data_and_blob_urls_are_not_kept(self):
        client = e2e_client.Client("a", 0)
        client._note(self.sent("data:image/png;base64," + "A" * 1000))
        client._note(self.sent("blob:http://localhost:8356/abc"))
        client._note({"method": "Network.requestWillBeSent", "params": {}})
        self.assertEqual(e2e_client.REQUEST_URLS, set())

    def test_a_websocket_counts_as_a_request_to_its_path(self):
        client = e2e_client.Client("a", 0)
        client._note({"method": "Network.webSocketCreated",
                      "params": {"url": "ws://localhost:8095/ws?token=x"}})
        client._note({"method": "Network.webSocketCreated", "params": {}})
        self.assertEqual(e2e_client.REQUEST_URLS, {"http://localhost:8095/ws?token=x"})

    def test_a_request_is_not_mistaken_for_a_console_line(self):
        client = e2e_client.Client("a", 0)
        client._note(self.sent("http://localhost:8095/me"))
        self.assertEqual(client._log, [])


class FakeTime:
    """A clock that only moves when the code under test sleeps."""

    def __init__(self):
        self.now = 1000.0

    def time(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class BootClient(e2e_client.Client):
    def __init__(self, boots_after_reload):
        super().__init__("t", 0)
        self.boots_after_reload = boots_after_reload
        self.reloaded = False
        self.shots = []

    def send(self, method, params=None):
        if method == "Page.reload":
            self.reloaded = True
        return {}

    def ev(self, expr):
        return self.reloaded and self.boots_after_reload

    def shot(self, tag):
        self.shots.append(tag)


class WaitForBootTest(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.object(e2e_client, "time", FakeTime())
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_a_page_that_never_booted_is_reloaded_once_and_then_boots(self):
        client = BootClient(boots_after_reload=True)
        client._wait_for_boot(timeout=8)
        self.assertTrue(client.reloaded)
        self.assertEqual(client.shots, [])

    def test_a_page_that_still_does_not_boot_leaves_a_shot_and_fails(self):
        client = BootClient(boots_after_reload=False)
        with self.assertRaisesRegex(AssertionError, "never booted"):
            client._wait_for_boot(timeout=2)
        self.assertEqual(client.shots, ["app-never-booted"])


class ClipboardPermissionTest(unittest.TestCase):
    def sent(self, fail_read=False):
        calls = []
        client = e2e_client.Client("t", 0)

        def send(method, params=None):
            calls.append(method)
            if method == "Runtime.evaluate":
                if fail_read:
                    raise RuntimeError("read failed")
                return {"result": {"result": {"value": "copied"}}}
            return {}
        client.send = send
        return client, calls

    def test_the_clipboard_grant_is_undone_after_the_read(self):
        client, calls = self.sent()
        client.allow_clipboard()
        self.assertEqual(client.read_clipboard(), "copied")
        self.assertEqual(calls, ["Browser.grantPermissions", "Runtime.evaluate",
                                 "Browser.resetPermissions"])

    def test_a_failed_read_still_resets_the_permissions(self):
        client, calls = self.sent(fail_read=True)
        with self.assertRaises(RuntimeError):
            client.read_clipboard()
        self.assertEqual(calls[-1], "Browser.resetPermissions")


if __name__ == "__main__":
    unittest.main()


class FakeSocket:
    def __init__(self, frames):
        self.frames = list(frames)
        self.sent = []

    def send(self, text):
        self.sent.append(json.loads(text))

    def recv(self):
        frame = self.frames.pop(0)
        if isinstance(frame, Exception):
            raise frame
        return json.dumps(frame)


class DeadBrowserTest(unittest.TestCase):
    def setUp(self):
        patched = mock.patch.object(e2e_client.e2e_evidence, "collect")
        patched.start()
        self.addCleanup(patched.stop)

    def client(self, frames):
        c = e2e_client.Client("alice", 0)
        c._ws = FakeSocket(frames)
        return c

    def test_a_socket_that_times_out_raises_browser_dead(self):
        c = self.client([TimeoutError("Connection timed out")])
        with self.assertRaises(BrowserDead) as caught:
            c.send("Page.navigate", {"url": "about:blank"})
        self.assertIn("alice", str(caught.exception))
        self.assertIn("Page.navigate", str(caught.exception))

    def test_a_beforeunload_prompt_is_accepted_so_the_command_can_finish(self):
        c = self.client([{"method": "Page.javascriptDialogOpening",
                          "params": {"type": "beforeunload"}}, {"id": 1, "result": {}}])
        self.assertEqual(c.send("Page.navigate"), {"id": 1, "result": {}})
        answer = c._ws.sent[-1]
        self.assertEqual(answer["method"], "Page.handleJavaScriptDialog")
        self.assertEqual(answer["params"], {"accept": True})


class ReloadSignInTest(unittest.TestCase):
    def client(self, screens, credentials):
        c = e2e_client.Client("alice", 0)
        c.credentials = credentials
        seen = iter(screens)
        c.find = lambda label, **_: label in next(seen, ())
        c.typed = []
        c.type_into = lambda label, text: c.typed.append((label, text))
        c.submit_sign_in = lambda settle=1: c.typed.append("submit")
        c.wait_url = lambda fragment: c.typed.append(("url", fragment))
        return c

    def test_a_reload_that_lands_on_sign_in_signs_in_again(self):
        c = self.client([("Username",), ("Username",)], ("alice", "pw"))
        c.sign_in_again_if_asked()
        self.assertEqual(c.typed, [("Username", "alice"), ("Password", "pw"),
                                   "submit", ("url", "#/channels")])

    def test_a_reload_that_kept_the_session_types_nothing(self):
        c = self.client([(), ("general",)], ("alice", "pw"))
        with mock.patch.object(e2e_client.time, "sleep"):
            c.sign_in_again_if_asked()
        self.assertEqual(c.typed, [])

    def test_a_client_that_never_signed_in_is_left_alone(self):
        c = self.client([("Username",)], None)
        c.sign_in_again_if_asked()
        self.assertEqual(c.typed, [])
