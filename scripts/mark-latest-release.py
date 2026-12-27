#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Keep GitHub's "latest release" on the newest client release that has its downloads.

Why it has to be re-asserted, and what of GitHub's API it relies on: docs/ci.md, latest-release.

usage: mark-latest-release.py  (GH_TOKEN and GITHUB_REPOSITORY from the environment)
"""
import json
import os
import subprocess
import sys

PREFIX = "client-v"
# macOS is left out: its build may fail without holding the others back.
NEEDED = (
    "slim-m-setup-{v}.exe",
    "slim-m-client-{v}-linux-amd64.tar.gz",
    "slim-m-client-{v}.flatpak",
    "slim-m-client-android-arm64-v8a.apk",
)


def version_of(release):
    parts = release["tag_name"].removeprefix(PREFIX).split(".")
    if len(parts) != 3 or not all(part.isdigit() for part in parts):
        return None
    return tuple(int(part) for part in parts)


def is_complete(release):
    version = release["tag_name"].removeprefix(PREFIX)
    attached = {a["name"] for a in release["assets"] if a.get("state", "uploaded") == "uploaded"}
    return all(name.format(v=version) in attached for name in NEEDED)


def newest_complete_client(releases):
    candidates = [
        r
        for r in releases
        if r["tag_name"].startswith(PREFIX)
        and not r["draft"]
        and not r["prerelease"]
        and version_of(r)
        and is_complete(r)
    ]
    if not candidates:
        return None
    return max(candidates, key=version_of)["tag_name"]


def gh(*args):
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def main():
    repo = os.environ["GITHUB_REPOSITORY"]
    tag = newest_complete_client(json.loads(gh("api", f"repos/{repo}/releases?per_page=100")))
    if tag is None:
        print("::warning::no client release has all its downloads, so latest is left as it is")
        return 0
    gh("release", "edit", tag, "--latest", "--repo", repo)
    print(f"latest release is {tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
