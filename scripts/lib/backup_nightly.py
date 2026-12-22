# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Runs backup.py's logic and then restore-drill.py's, and writes the outcome to a status file.

This is the body of the `backup` compose profile (deploy/README.md, "Nightly verified
backups"). The server reads `status.json` from a read-only mount and shows it in Storage; it
never starts a backup itself. The file is replaced atomically, and a failed run keeps the
time of the last good one so "last verified" stays truthful through an outage.

A backup that finished but found gaps in the live deployment is still drilled: the drill is
the judge of the mirror, and the backup's notes ride along in the status as `warnings`, which
the server shows beside a failed drill as its likely cause. Every run prunes the mirror's
versions/ that no retained snapshot references; SLIMM_BACKUP_PRUNE_MIRROR=1 (or --prune-mirror)
prunes the mirror files too.
"""
import argparse
import contextlib
import io
import json
import os
import re
import shutil
import signal
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

import backup_age
import backup_lib
import restore_drill_lib

STATUS_FILE = "status.json"
MAX_ERROR_CHARS = 300
CATCH_UP_AFTER_MS = 24 * 60 * 60 * 1000
# The lines restore_drill_lib and backup_age.drill print for each thing that failed.
_DRILL_PROBLEM = re.compile(r"^(MISSING|MISMATCH|MALFORMED|BROKEN)\b|^integrity_check: (?!ok$)")


def _env_flag(name):
    return os.environ.get(name, "").strip().lower() in ("1", "true", "yes", "on")


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--database-path", default=os.environ.get("SLIMM_DATABASE_PATH", "/data/slimm.db"))
    parser.add_argument("--media-dir", default=os.environ.get("SLIMM_ATTACHMENTS_DIR", "/data/media"))
    parser.add_argument("--modules-dir", default=os.environ.get("SLIMM_MODULES_DIR"))
    parser.add_argument("--backup-root", required=True)
    parser.add_argument("--status-dir", required=True, help="where status.json is written")
    parser.add_argument("--keep", type=int, default=14, help="database snapshots to keep")
    parser.add_argument("--at-hour", type=int, default=3, help="UTC hour of the nightly run")
    parser.add_argument("--prune-mirror", action="store_true",
                        default=_env_flag("SLIMM_BACKUP_PRUNE_MIRROR"),
                        help="forget mirror files no retained snapshot references "
                        "(default: $SLIMM_BACKUP_PRUNE_MIRROR); versions are pruned on every run")
    parser.add_argument("--age-recipients", default=os.environ.get("SLIMM_BACKUP_AGE_RECIPIENTS") or None,
                        help="an age recipient file; with it the snapshot is encrypted and the drill "
                        "checks ciphertext digests instead of restoring")
    parser.add_argument("--once", action="store_true", help="run one backup and exit")
    return parser.parse_args(argv)


def _last_line(text):
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return lines[-1] if lines else ""


def _captured(fn, argv):
    """What fn returned (None if it raised, which counts as a failure) and what it printed."""
    out, err = io.StringIO(), io.StringIO()
    result = None
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        try:
            result = fn(argv)
        except Exception as exc:  # noqa: BLE001 - any failure is a failed backup, not a crash
            err.write(f"{type(exc).__name__}: {exc}\n")
    return result, out.getvalue(), err.getvalue()


def _backup_argv(args):
    argv = ["--database-path", args.database_path, "--media-dir", args.media_dir,
            "--backup-root", args.backup_root, "--keep", str(args.keep)]
    if args.modules_dir:
        argv += ["--modules-dir", args.modules_dir]
    if args.prune_mirror:
        argv.append("--prune-mirror")
    if args.age_recipients:
        argv += ["--age-recipients", args.age_recipients]
    return argv


def _backup(args):
    result, out, err = _captured(lambda argv: backup_lib.take_backup(backup_lib.parse_args(argv)),
                                 _backup_argv(args))
    code, warnings = result or (backup_lib.EXIT_FAILED, [])
    if code in (0, backup_lib.EXIT_WARNINGS):
        return True, "", warnings, None
    if code == backup_lib.EXIT_UNVERIFIED:
        return True, "", warnings, _drill_problem(out + err)
    return False, _last_line(err) or _last_line(out), warnings, None


def _drill(args):
    if args.age_recipients:
        drill = backup_age.drill
        code, out, err = _captured(lambda argv: drill(argv[0]), [args.backup_root])
    else:
        code, out, err = _captured(lambda argv: restore_drill_lib.run(restore_drill_lib.parse_args(argv)),
                                   ["--backup-root", args.backup_root])
    if code == 0:
        return True, ""
    return False, _drill_problem(out + err)


def _drill_problem(printed):
    """The drill's first failure and how many more there were, else its last line."""
    lines = [" ".join(line.split()) for line in printed.splitlines()]
    lines = [line for line in lines if line and line != "FAIL"]
    problems = [line for line in lines if _DRILL_PROBLEM.match(line)]
    if not problems:
        return lines[-1] if lines else "the restore drill failed"
    more = len(problems) - 1
    if not more:
        return problems[0]
    plural = "s" if more > 1 else ""
    return f"{problems[0]} (and {more} more problem{plural})"


def _newest_snapshot_bytes(backup_root):
    snapshots = sorted([*Path(backup_root, "db").glob("slimm-*.db"), *backup_age.encrypted_snapshots(backup_root)])
    return snapshots[-1].stat().st_size if snapshots else None


def _free_bytes(backup_root):
    """Free bytes on the backup target, which the server's blob sweep reads before it seals."""
    try:
        return shutil.disk_usage(backup_root).free
    except OSError:
        return None


def _previous(status_dir):
    try:
        return json.loads(Path(status_dir, STATUS_FILE).read_text())
    except (OSError, ValueError):
        return {}


def write_status(status_dir, status):
    directory = Path(status_dir)
    directory.mkdir(parents=True, exist_ok=True)
    partial = directory / f".{STATUS_FILE}.partial"
    partial.write_text(json.dumps(status, indent=2))
    os.replace(partial, directory / STATUS_FILE)


def run_once(args, now_ms=None):
    """One backup then one drill, unless the backup failed; returns the status that was written."""
    started = time.time()
    previous = _previous(args.status_dir)
    ok, error, warnings, unverified = _backup(args)
    stage = "backup"
    if ok:
        stage = "drill"
        ok, error = _drill(args)
        if ok and unverified:
            ok, error = False, unverified
    finished_ms = now_ms if now_ms is not None else int(time.time() * 1000)
    size = _newest_snapshot_bytes(args.backup_root)
    status = {
        "version": 1,
        "ok": ok,
        "stage": stage,
        "error": None if ok else f"{stage}: {error}"[:MAX_ERROR_CHARS],
        "finished_at_ms": finished_ms,
        "duration_s": round(time.time() - started, 1),
        "snapshot_bytes": size,
        "warnings": warnings,
        "last_verified_at_ms": finished_ms if ok else previous.get("last_verified_at_ms"),
        "last_verified_bytes": size if ok else previous.get("last_verified_bytes"),
        "target_free_bytes": _free_bytes(args.backup_root),
    }
    write_status(args.status_dir, status)
    return status


def seconds_until(now, hour):
    """Seconds from `now` (aware, UTC) to the next `hour`:00."""
    target = now.replace(hour=hour, minute=0, second=0, microsecond=0)
    if target <= now:
        target += timedelta(days=1)
    return (target - now).total_seconds()


def needs_catch_up(status_dir, now_ms):
    """Whether the last run is missing or too old for the nightly wait to be trusted."""
    finished = _previous(status_dir).get("finished_at_ms")
    if not isinstance(finished, (int, float)) or isinstance(finished, bool):
        return True
    return now_ms - finished > CATCH_UP_AFTER_MS


def exit_on_terminate():
    """Turns docker's stop signal into an exit, which a bare python PID 1 would ignore until the kill."""
    signal.signal(signal.SIGTERM, lambda _signum, _frame: sys.exit(128 + signal.SIGTERM))


def main(argv):
    args = parse_args(argv)
    exit_on_terminate()
    if args.once:
        return 0 if run_once(args)["ok"] else 1
    if needs_catch_up(args.status_dir, int(time.time() * 1000)):
        run_once(args)
    while True:
        time.sleep(seconds_until(datetime.now(timezone.utc), args.at_hour))
        status = run_once(args)
        print(f"backup {'verified' if status['ok'] else 'FAILED: ' + status['error']}", flush=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
