#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Starts the check of Erlang's terms, which erlpack reads and compares with JSON. Arguments as person.py."""

import json
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from person import WAIT, Bot, call, people

SAID = {"plain": None, "zlib-stream": None, "broken": 4002}


def main():
    owner, _ = people()
    # View, send, add reactions.
    made = call("POST", "/bots", {"username": "check-terms", "permissions": 2 | 4 | 512}, owner)
    bot = Bot(made["token"], "terms")
    until = time.monotonic() + 2 * WAIT
    while not bot.step("done") and not bot.step("error") and time.monotonic() < until:
        time.sleep(0.1)
    found = [{"step": step, "value": value} in bot.said for step, value in SAID.items()]
    for step, good in zip(SAID, found):
        print(f"{'ok  ' if good else 'FAIL'} erlpack: {step}", flush=True)
    if not all(found):
        print(json.dumps(bot.said[-12:], indent=1))
    bot.stop()
    sys.exit(0 if all(found) else 1)


main()
