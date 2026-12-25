# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Samples how many processor cores a container uses, once a second, split by thread name; run it on the docker host."""
import collections, glob, subprocess, sys, time

name, seconds, out = sys.argv[1], float(sys.argv[2]), sys.argv[3]


def docker(*command):
    return subprocess.run(["docker", *command], capture_output=True, text=True, check=True).stdout


# The name is only compared with docker's own list, so whatever was typed never becomes part of a command.
running = dict(line.split() for line in docker("ps", "--no-trunc", "--format", "{{.Names}} {{.ID}}").splitlines())
if name not in running:
    raise SystemExit("no running container has that name")
container = running[name]
group = f"/sys/fs/cgroup/system.slice/docker-{container}.scope"
pid = docker("inspect", "--format", "{{.State.Pid}}", container).strip()


def group_seconds():
    with open(f"{group}/cpu.stat") as stat:
        return int(stat.readline().split()[1]) / 1e6


def without_number(thread):
    """`stt-1` and `worker_2` as `stt` and `worker`."""
    plain = thread.rstrip("0123456789")
    return plain[:-1] if plain != thread and plain.endswith(("-", "_")) else plain


def thread_seconds():
    found = collections.Counter()
    for path in glob.glob(f"/proc/{pid}/task/*/stat"):
        try:
            with open(path) as stat:
                line = stat.read()
        except OSError:
            continue
        thread = without_number(line[line.index("(") + 1 : line.rindex(")")])
        spent = line[line.rindex(")") + 2 :].split()
        found[(path.split("/")[4], thread)] = (int(spent[11]) + int(spent[12])) / 100
    return found


start, before, threads, ends = time.time(), group_seconds(), thread_seconds(), time.time() + seconds
by_name, last = collections.Counter(), time.time()
with open(out, "w") as rows:
    while time.time() < ends:
        time.sleep(1)
        now, spent, current = time.time(), group_seconds(), thread_seconds()
        for key, value in current.items():
            by_name[key[1]] += value - threads.get(key, 0)
        rows.write(f"{now:.2f} {(spent - before) / (now - last):.3f}\n")
        rows.flush()
        before, threads, last = spent, current, now
    for thread, value in by_name.most_common():
        rows.write(f"# {thread} {value:.2f}\n")
