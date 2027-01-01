#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Reads one app's whole screen reader tree over and over until the app or this program ends. One JSON line per second on what it read.

    mac_reader.py PID
"""
import json
import os
import sys
import time

import mac_api
import mac_tree


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def read(pid, api=mac_api, out=sys.stdout, clock=time.monotonic, lives=alive):
    app, count, things, told = api.app(pid), 0, 0, clock()
    while lives(pid):
        things = len(mac_tree.walk(api.get(app, "AXWindows") or [], api.attributes, lambda one: False))
        count += bool(things)
        if clock() > told + 1:
            told = clock()
            print(json.dumps({"reads": count, "things": things}), file=out, flush=True)
        time.sleep(0.01)
    return count


if __name__ == "__main__":
    read(int(sys.argv[1]))
