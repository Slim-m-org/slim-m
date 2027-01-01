# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The web app in Chrome without a window. The pointer and the keys are real input events, never a click on a page element."""
import base64
import io
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

import psutil
from PIL import Image
from playwright.sync_api import sync_playwright

from driver import Common, NotSeen

HERE = Path(__file__).parent
SIZE = [int(v) for v in os.environ.get("LAB_SIZE", "1280x800").split("x")]
# Sound never leaves the browser: the page's own ears hear it (page_media.js), the machine's loudspeaker does not.
FLAGS = ["--mute-audio", "--disable-audio-output", "--enable-unsafe-swiftshader", "--disable-background-networking", "--disable-component-update", "--no-first-run",
         # A Mac has a graphics card for this; elsewhere nobody's card is touched.
         *([] if sys.platform == "darwin" else ["--use-gl=angle", "--use-angle=swiftshader"])]
CARD = "() => { const gl = document.createElement('canvas').getContext('webgl2'); return gl ? gl.getParameter(gl.getExtension('WEBGL_debug_renderer_info')?.UNMASKED_RENDERER_WEBGL ?? gl.RENDERER) : 'none'; }"


class Driver(Common):
    def __init__(self):
        super().__init__()
        self.play = sync_playwright().start()
        self.context = self.page = None
        self.lines = []
        self.pasted, self.kept = False, 0
        self.profile = tempfile.mkdtemp(prefix="lab-chrome-")

    def do_start(self, url, width=SIZE[0], height=SIZE[1], reader=True, phone=False, scale=1):
        self.reader, self.scale = reader, scale
        self.context = self.play.chromium.launch_persistent_context(
            self.profile, channel="chrome", headless=True, args=FLAGS, bypass_csp=True, env={**os.environ, "PULSE_SERVER": "unix:/nonexistent"},
            viewport={"width": width, "height": height}, device_scale_factor=scale, has_touch=phone, is_mobile=phone, permissions=["microphone", "camera", "clipboard-read", "clipboard-write", "notifications"])
        self.context.add_init_script(f"window.labNumber = {self.number}")
        self.context.add_init_script(path=HERE / "page_media.js")
        self.context.add_init_script(path=HERE / "focus_log.js")
        self.page = self.context.pages[0]
        self.page.on("console", lambda m: self.lines.append(f"{m.type}: {m.text}"))
        self.page.on("pageerror", lambda e: self.lines.append(f"pageerror: {e}"))
        self.page.on("requestfailed", lambda r: self.lines.append(f"requestfailed: {r.method} {r.url} {r.failure}"))
        self.page.on("response", lambda r: r.status >= 400 and self.lines.append(f"response {r.status}: {r.request.method} {r.url}"))
        self.do_open(url)

    def do_open(self, url):
        self.page.goto(url, wait_until="load", timeout=60000)
        self._reader_on()

    def do_reload(self):
        self.pasted = False
        self.page.reload(wait_until="load", timeout=60000)
        self._reader_on()

    def do_reader(self):
        self.page.wait_for_url("**/app/**", timeout=30000)
        self._reader_on()

    def _reader_on(self):
        if self.reader and "/app" in self.page.url:
            self.page.wait_for_selector("flt-semantics-placeholder", state="attached", timeout=60000)
            self.page.evaluate("document.querySelector('flt-semantics-placeholder').click()")

    def do_stop(self):
        if self.context:
            self.context.close()
        self.context = self.page = None

    def do_browser(self):
        return {"browser": self.page.evaluate("navigator.userAgent"), "draws with": self.page.evaluate(CARD)}

    def programs(self):
        """The driver's own child, which has the browser under it."""
        return [child.pid for child in psutil.Process().children()]

    def close(self):
        self.do_stop()
        self.play.stop()
        shutil.rmtree(self.profile, ignore_errors=True)

    def screen(self):
        return {**self.page.viewport_size, "scale": self.scale}

    def elements(self, every=False):
        return self.page.evaluate((HERE / "semantics.js").read_text(), every)

    def do_shot(self, path, width=None, quality=60, real=False):
        """`real` keeps every pixel of a screen with a scale above 1."""
        if not real:
            return super().do_shot(path, width, quality)
        image = Image.open(io.BytesIO(self.page.screenshot(type="png", scale="device", timeout=30000)))
        image.convert("RGB").save(path, quality=quality)
        return [image.width, image.height]

    def picture(self):
        if not self.page:
            raise NotSeen("no page is open yet")
        return Image.open(io.BytesIO(self.page.screenshot(type="png", scale="css", timeout=30000)))

    def click(self, x, y, button=1, hold=0.05):
        mouse = self.page.mouse
        mouse.move(x, y)
        mouse.down(button={1: "left", 3: "right"}[button])
        self.page.wait_for_timeout(hold * 1000)
        mouse.up(button={1: "left", 3: "right"}[button])

    def do_hover(self, **what):
        item = self.locate(**what)
        self.page.mouse.move(item["x"] + item["w"] / 2, item["y"] + item["h"] / 2, steps=4)

    def do_type(self, text, delay=0.02):
        self.page.keyboard.type(text, delay=delay * 1000)

    def do_key(self, key):
        self.page.keyboard.press(key)

    def do_scroll(self, dy, x=None, y=None):
        size = self.page.viewport_size
        self.page.mouse.move(x or size["width"] / 2, y or size["height"] / 2)
        self.page.mouse.wheel(0, dy)

    def do_paste_file(self, path):
        """Puts a picture on the clipboard and presses Ctrl+V."""
        self.pasted = True
        data = base64.b64encode(Path(path).read_bytes()).decode()
        self.page.evaluate("""async d => navigator.clipboard.write([new ClipboardItem({'image/png': await (await fetch('data:image/png;base64,' + d)).blob()})])""", data)
        self.page.keyboard.press("ControlOrMeta+V")

    def copy(self, text):
        self.page.evaluate("t => navigator.clipboard.writeText(t)", text)

    def do_clipboard(self):
        return self.page.evaluate("navigator.clipboard.readText()")

    def do_over(self, **what):
        """What a pointer meets in the middle of a field instead of the field itself, or nothing."""
        item = self.settled(0.25, **what)
        return self.page.evaluate("""([x, y]) => {
            const top = document.elementFromPoint(x, y);
            if (!top || top.tagName === 'TEXTAREA' || top.tagName === 'INPUT') return '';
            const box = top.getBoundingClientRect();
            return `${top.tagName.toLowerCase()} ${Math.round(box.width)}x${Math.round(box.height)}`;
        }""", [item["x"] + item["w"] / 2, item["y"] + item["h"] / 2])

    def do_focus_log(self, why):
        """Where the focus went on this page so far, into this friend's folder of the run."""
        told = self.page.evaluate("window.labFocus ? labFocus.dump() : null")
        if told:
            self.kept += 1
            (Path(os.environ.get("LAB_FILES", ".")) / f"focus-{self.kept:02d}-{why}.json").write_text(json.dumps(told, indent=1))
        return told and told["now"]

    def focus_record(self, why):
        # One that worked after a picture, to lay beside one that did not.
        if why == "worked":
            if not self.pasted:
                return
            self.pasted = False
        self.do_focus_log(why)

    def do_attach_file(self, path, **what):
        with self.page.expect_file_chooser(timeout=10000) as chooser:
            self.do_tap(**what)
        chooser.value.set_files(path)

    def do_log(self):
        return self.lines

    def do_background(self):
        """Another tab in front: the page is told it is hidden, as when somebody changes tabs."""
        self.other = self.context.new_page()
        self.other.bring_to_front()

    def do_foreground(self):
        self.page.bring_to_front()
        self.other.close()

    def do_shown(self):
        return self.page.evaluate("document.visibilityState") == "visible"

    def do_turn(self):
        size = self.page.viewport_size
        self.page.set_viewport_size({"width": size["height"], "height": size["width"]})

    def do_size(self, width, height):
        self.page.set_viewport_size({"width": width, "height": height})
        return [width, height]

    def do_say(self, path):
        return self.page.evaluate("wave => labMedia.say(wave)", base64.b64encode(Path(path).read_bytes()).decode())

    def do_record(self, folder):
        self.folder = Path(folder)
        self.folder.mkdir(parents=True, exist_ok=True)
        return self.page.evaluate("labMedia.record()")

    def do_record_stop(self):
        told = self.page.evaluate("labMedia.stop()")
        for name, kept in told.items():
            (self.folder / f"{name}.s16").write_bytes(base64.b64decode(kept["data"]))
        facts = {"rate": 16000, "starts": {name: kept["start"] for name, kept in told.items()}, "missing_s": {name: round(kept["missing"], 3) for name, kept in told.items()}}
        (self.folder / "sound.json").write_text(json.dumps(facts))
        return facts["starts"]

    def do_js(self, code):
        return self.page.evaluate(code)
