#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Writes the start pages and the style, and fills the shared parts of every page, as deploy/start/switches.toml says.

    scripts/build-start-pages.py                      write them into deploy/site
    scripts/build-start-pages.py --check              fail if deploy/site is not what the switches and deploy/start/links.toml say
    scripts/build-start-pages.py --switches F --out D the whole site into folder D, with other switches

A choice that is switched off is not hidden in the page, it is not in deploy/site at all.
"""
import argparse
import filecmp
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))
import site_choice  # noqa: E402
import site_links  # noqa: E402
import site_shell  # noqa: E402
import start_pages  # noqa: E402
import start_slack  # noqa: E402
import start_words  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "deploy/site"
SWITCHES = ROOT / "deploy/start/switches.toml"
MADE = ("start", "move/slack", "home/plans.js", "home/plans.css")


def clear(site: Path) -> None:
    for name in MADE:
        path = site / name
        if path.is_dir():
            shutil.rmtree(path)
        else:
            path.unlink(missing_ok=True)


def build(site: Path, switches: Path) -> None:
    clear(site)
    state = start_pages.read_switches(switches)
    chosen = site_choice.rules((*start_words.SYSTEM_NAMES, *(one["name"] for one in site_choice.host_systems())))
    # The pages carry the hash of the style, so it has to be there first.
    (site / "home/site.css").write_text(site_shell.style(chosen), encoding="utf-8")
    for name, text in {**start_pages.files(state, site), **start_slack.files(state, site)}.items():
        path = site / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


def tree(site: Path) -> set[str]:
    return {str(p.relative_to(site)) for p in site.rglob("*") if p.is_file()}


def differences(site: Path, switches: Path) -> list[str]:
    with tempfile.TemporaryDirectory() as folder:
        fresh = Path(folder) / "site"
        shutil.copytree(site, fresh)
        build(fresh, switches)
        names = tree(site) | tree(fresh)
        same, _, _ = filecmp.cmpfiles(site, fresh, names, shallow=False)
        return sorted(names - set(same))


def main() -> int:
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args.add_argument("--switches", type=Path, default=SWITCHES)
    args.add_argument("--out", type=Path)
    args.add_argument("--check", action="store_true")
    given = args.parse_args()
    if given.check:
        state = start_pages.read_switches(given.switches)
        wrong = site_links.problems(site_links.sources(), site_links.listed(), tuple(filter(None, (state.signup, state.plans, state.invited))))
        for line in wrong:
            print(line, file=sys.stderr)
        if any("not in deploy/start/links.toml" in line for line in wrong):
            return 1
        stale = differences(SITE, given.switches)
        for name in stale:
            print(f"{name} is not what the switches say, run scripts/build-start-pages.py", file=sys.stderr)
        return 1 if stale or wrong else 0
    if given.out:
        shutil.copytree(SITE, given.out, dirs_exist_ok=True)
    build(given.out or SITE, given.switches)
    return 0


if __name__ == "__main__":
    sys.exit(main())
