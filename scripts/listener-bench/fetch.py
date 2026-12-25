# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Downloads the benchmark's sources into a folder and checks each against sources.lock; --lock writes that file."""
import hashlib, itertools, json, subprocess, sys
from pathlib import Path

HERE = Path(__file__).parent
LOCK = HERE / "sources.lock"


def expand(entry):
    keys = [key for key, value in entry.items() if isinstance(value, list)]
    for values in itertools.product(*(entry[key] for key in keys)):
        filled = dict(zip(keys, values))
        yield entry["path"].format(**filled), entry["url"].format(**filled)


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def main():
    root, lock = Path(sys.argv[1]), "--lock" in sys.argv
    pinned = {} if lock else {name: checksum for checksum, name in (line.split("  ") for line in LOCK.read_text().splitlines())}
    seen = {}
    for entry in json.loads((HERE / "sources.json").read_text()):
        for name, url in expand(entry):
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            if not path.exists():
                part = path.with_suffix(".part")
                agent = "listener-bench/1.0"
                subprocess.run(["curl", "-fsSL", "--proto", "=https", "--retry", "8", "--retry-all-errors",
                                "--retry-delay", "15", "-A", agent, "-o", part, url], check=True)
                part.rename(path)
            seen[name] = digest(path)
            if not lock and seen[name] != pinned[name]:
                raise SystemExit(f"{name} does not match sources.lock")
    if lock:
        LOCK.write_text("".join(f"{value}  {name}\n" for name, value in seen.items()))


main()
