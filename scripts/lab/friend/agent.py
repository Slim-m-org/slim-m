# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""One friend's helper. Reads one JSON request per line, answers one JSON line; PLATFORM names the module that has the Driver."""
import importlib
import json
import os
import sys
import threading
import time
import traceback

from driver import WAITING

TELL_S = 10


def tell_waiting(out, lock, now):
    """A request that takes long says what it is blocked on, so that the script's "no answer" can name it."""
    while True:
        time.sleep(TELL_S)
        asked = list(now)
        if asked:
            held = list(WAITING)
            what = ", in that ".join(f"{name} ({time.monotonic() - since:.0f} s)" for name, since in held) or "no program it asked: its own work"
            with lock:
                out.write(json.dumps({"id": asked[0], "waiting": f"{asked[1]}: {what}"}) + "\n")


def main():
    out = os.fdopen(os.dup(1), "w", buffering=1)
    os.dup2(2, 1)
    driver = importlib.import_module(os.environ["PLATFORM"]).Driver()
    out.write(json.dumps({"ready": True}) + "\n")
    lock, now = threading.Lock(), []
    threading.Thread(target=tell_waiting, args=(out, lock, now), daemon=True).start()
    for line in sys.stdin:
        ask = json.loads(line)
        now[:] = [ask["id"], ask["do"]]
        try:
            answer = {"id": ask["id"], "value": getattr(driver, "do_" + ask["do"])(**ask.get("args", {}))}
        except Exception as error:
            answer = {"id": ask["id"], "error": f"{type(error).__name__}: {error}", "where": traceback.format_exc()[-1500:]}
        now.clear()
        with lock:
            out.write(json.dumps(answer) + "\n")
    driver.close()


main()
