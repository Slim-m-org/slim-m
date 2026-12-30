#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Before the story: what the Mac friend's helper can see and do on this Mac, each thing for itself, so that a failed story can be told from a blind helper.

    mac_probe.py APP OUT
"""
import json
import os
import sys
import time
import traceback
from pathlib import Path

app, out = (Path(p).resolve() for p in sys.argv[1:3])
os.environ["LAB_APP"] = str(app)
sys.path.insert(0, str(Path(__file__).resolve().parent / "friend"))
import eyes  # noqa: E402
import mac_api  # noqa: E402
import macos  # noqa: E402

out.mkdir(parents=True, exist_ok=True)
driver, failed = None, []


def tried(what, act):
    begin = time.monotonic()
    try:
        told = act()
    except Exception:  # Each answer counts for itself.
        failed.append(what)
        told = traceback.format_exc()[-700:]
    print(f"{'FAIL' if what in failed else 'ok  '} {time.monotonic() - begin:5.1f} s  {what}: {json.dumps(told, ensure_ascii=False, default=str)[:900]}", flush=True)
    return told


def keep(name, value):
    (out / name).write_text(json.dumps(value, indent=1, ensure_ascii=False, default=str))
    return len(value.get("items", value))


def named():
    return [f"{i['role']} {i['name'] or i['value']!r}"[:60] for i in driver.elements()]


tried("rights of this helper", mac_api.rights)
tried("sizes of the screen", lambda: [mac_api.display(), mac_api.displays()])
driver = macos.Driver()
tried("how words are read in a picture", eyes.way_to_read)
tried("sound devices", lambda: macos.run("SwitchAudioSource", "-a").decode().split("\n"))
tried("the app starts", lambda: driver.do_start(width=1200, height=700))
tried("a picture", lambda: driver.do_shot(str(out / "start.webp")))
tried("the windows around", lambda: keep("around.json", driver.do_around()))
tried("the tree", lambda: keep("tree-start.json", driver.do_view()))
tried("names in the tree", named)
tried("words in the picture", lambda: driver.do_read()[:30])
tried("a tap", lambda: driver.do_tap(name="Connect to a Space", timeout=40))
tried("a field that is named by what stands in it", lambda: driver.do_find(name="chat.example", role="field"))
tried("typing", lambda: driver.do_fill(name="chat.example", role="field", text="http://Größe-1.example/a_b?c=1"))
tried("all of it copied", lambda: [driver.do_key("Control+a"), driver.do_key("Control+c"), time.sleep(0.5), driver.do_clipboard()][-1])
tried("the tree after that", lambda: keep("tree-typed.json", driver.do_view()))
tried("a picture after that", lambda: driver.do_shot(str(out / "typed.webp")))
tried("two sizes", lambda: [driver.do_size(800, 600), driver.do_size(1100, 700)])
tried("hidden and back", lambda: [driver.do_background(), driver.do_shown(), driver.do_foreground(), driver.do_shown()])
tried("the pattern window", driver.do_show_pattern)
tried("the pattern in the picture", lambda: [time.sleep(1), driver.do_codes(), driver.do_shot(str(out / "pattern.webp"))])
tried("what the system asked", lambda: driver.questions.told)
tried("the app ends", driver.do_stop)
tried("its log", lambda: (out / "app.log").write_text("\n".join(driver.do_log())))
driver.close()
print(f"{len(failed)} failed: {failed}")
sys.exit(bool(failed))
