# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""One friend's helper. Reads one JSON request per line, answers one JSON line; PLATFORM names the module that has the Driver."""
import contextlib
import importlib
import json
import os
import sys
import threading
import traceback

import eyes


def learn_to_read():
    """The first reading of a picture on a rented Mac takes most of a minute, which a wait for a message must not be charged with."""
    with contextlib.suppress(Exception):  # A look that needs it says why it cannot read.
        eyes.way_to_read()


def main():
    out = os.fdopen(os.dup(1), "w", buffering=1)
    os.dup2(2, 1)
    driver = importlib.import_module(os.environ["PLATFORM"]).Driver()
    out.write(json.dumps({"ready": True}) + "\n")
    threading.Thread(target=learn_to_read, daemon=True).start()
    for line in sys.stdin:
        ask = json.loads(line)
        try:
            answer = {"id": ask["id"], "value": getattr(driver, "do_" + ask["do"])(**ask.get("args", {}))}
        except Exception as error:
            answer = {"id": ask["id"], "error": f"{type(error).__name__}: {error}", "where": traceback.format_exc()[-1500:]}
        out.write(json.dumps(answer) + "\n")
    driver.close()


main()
