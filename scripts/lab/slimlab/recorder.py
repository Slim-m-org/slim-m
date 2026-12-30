# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""One folder per run: every action with its time and what was seen. Small enough to keep."""
import json
import threading
import time
from pathlib import Path


def pick(value, limit=400):
    text = json.dumps(value, ensure_ascii=False)
    return value if len(text) <= limit else text[:limit] + "..."


class Recorder:
    """`private` is for what is not kept with the run: the database, pictures and sentences on their way."""

    def __init__(self, folder, private, **facts):
        self.folder, self.private, self.begin = Path(folder), Path(private), time.time()
        self.folder.mkdir(parents=True)
        self.private.mkdir(parents=True, exist_ok=True)
        self.lock = threading.Lock()
        self.events = (folder / "events.jsonl").open("a", buffering=1)
        self.shots = 0
        self.facts = {"begin": self.begin, **facts}
        self.save()

    def save(self, **more):
        self.facts.update(more)
        (self.folder / "run.json").write_text(json.dumps(self.facts, indent=1, ensure_ascii=False))

    def write(self, who, what, **more):
        with self.lock:
            self.events.write(json.dumps({"t": round(time.time() - self.begin, 3), "who": who, "do": what, **more}, ensure_ascii=False) + "\n")

    def close(self, **result):
        self.save(end=time.time(), **result)
        self.events.close()
