#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Checks every link of the website and names each broken one with its pages.

    scripts/check-site-links.py             everything, outside addresses over the network
    scripts/check-site-links.py --internal  only what the files of this repository can answer

A site that refuses robots (403 or 429) is a warning. The weekly run is .github/workflows/site-links.yml.
"""
import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import site_link_check  # noqa: E402


def main() -> int:
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args.add_argument("--internal", action="store_true")
    broken = site_link_check.internal()
    asked = 0
    if not args.parse_args().internal:
        more, refused, asked = site_link_check.outside()
        broken += more
        for line in refused:
            print(f"::warning::{line}")
    for line in broken:
        print(f"::error::{line}")
    print(f"{len(site_link_check.used())} addresses, {asked} of them asked over the network, {len(broken)} broken")
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
