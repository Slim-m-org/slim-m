#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Writes the app's list of slim-m's own bots from a slim-bots checkout.

    scripts/update-bot-catalogue.py ../slim-bots/bots/catalogue.json
    scripts/update-bot-catalogue.py ../slim-bots/bots/catalogue.json --check   fail if the app's list differs

Run it once the images of that version are published: the app hands out compose files that name them.
"""
import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import bot_catalogue  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("catalogue", type=Path)
    parser.add_argument("--check", action="store_true", help="change nothing, fail if the app's list differs")
    parser.add_argument("--sample", action="store_true", help="mark the list as a stand-in for the real one")
    given = parser.parse_args()
    try:
        asset = bot_catalogue.for_app(json.loads(given.catalogue.read_text(encoding="utf-8")), sample=given.sample)
    except (OSError, ValueError) as error:
        print(f"{given.catalogue}:\n{error}", file=sys.stderr)
        return 1
    text = bot_catalogue.written(asset)
    if given.check:
        if bot_catalogue.ASSET.read_text(encoding="utf-8") == text:
            return 0
        print(f"{bot_catalogue.ASSET} differs from {given.catalogue}; run this without --check", file=sys.stderr)
        return 1
    bot_catalogue.ASSET.parent.mkdir(parents=True, exist_ok=True)
    bot_catalogue.ASSET.write_text(text, encoding="utf-8")
    print(f"{len(asset['bots'])} bots at version {asset['version']} written to {bot_catalogue.ASSET}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
