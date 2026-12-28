# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A PipeWire and PulseAudio server of its own, so a harness never plays into the owner's speakers.

The owner's session routes streams by application name into real sinks and remembers volumes, so a test client's playback would be heard on the headset and measured against rules nobody wrote down.
This starts pipewire, wireplumber and pipewire-pulse under a private runtime directory and session bus, with none of the owner's configuration or hardware, and points PULSE_SERVER at it for everything started inside the block.
"""
import contextlib
import glob
import os
import shutil
import subprocess
import tempfile
import time

from desktop_audio import _stop_group

NO_HARDWARE = ("wireplumber.profiles = { main = { hardware.audio = disabled, "
               "hardware.bluetooth = disabled, hardware.video-capture = disabled } }\n")

START = "pipewire & sleep 1; wireplumber & sleep 2; pipewire-pulse & wait"


def _private_env(root):
    env = {k: v for k, v in os.environ.items() if k not in ("PULSE_SERVER", "PULSE_SINK", "PULSE_SOURCE")}
    env.update(XDG_RUNTIME_DIR=root, PIPEWIRE_RUNTIME_DIR=root,
               PULSE_RUNTIME_PATH=os.path.join(root, "pulse"))
    for var, sub in (("XDG_CONFIG_HOME", "config"), ("XDG_STATE_HOME", "state"),
                     ("XDG_DATA_HOME", "data"), ("XDG_CACHE_HOME", "cache")):
        env[var] = os.path.join(root, sub)
        os.makedirs(env[var], exist_ok=True)
    rules = os.path.join(env["XDG_CONFIG_HOME"], "wireplumber", "wireplumber.conf.d")
    os.makedirs(rules, exist_ok=True)
    with open(os.path.join(rules, "50-no-hardware.conf"), "w", encoding="utf-8") as out:
        out.write(NO_HARDWARE)
    # The shipped files without their conf.d folders, where a distribution adds network speakers.
    env["PIPEWIRE_CONFIG_DIR"] = plain = os.path.join(root, "pipewire")
    os.makedirs(plain, exist_ok=True)
    for shipped in glob.glob("/usr/share/pipewire/*.conf"):
        shutil.copy(shipped, plain)
    return env


def _real_devices(listing):
    """Names in `pactl list short` output that belong to a real or network device."""
    names = [line.split("\t")[1] for line in listing.splitlines() if "\t" in line]
    return [n for n in names if n.startswith(("alsa_", "bluez_", "raop_", "v4l2_"))]


def _refuse_hardware(server):
    env = {**os.environ, "PULSE_SERVER": server}
    found = []
    for kind in ("sources", "sinks"):
        found += _real_devices(subprocess.run(["pactl", "list", "short", kind], env=env, check=True,
                                              capture_output=True, text=True).stdout)
    if found:
        raise AssertionError(f"the private audio server sees real devices: {found}")


def _await_server(server, proc, timeout=30):
    deadline = time.time() + timeout
    env = {**os.environ, "PULSE_SERVER": server}
    while time.time() < deadline:
        if proc.poll() is not None:
            raise AssertionError(f"the private audio server exited ({proc.returncode})")
        if subprocess.run(["pactl", "info"], env=env, capture_output=True).returncode == 0:
            return
        time.sleep(0.3)
    raise AssertionError("the private audio server never answered")


@contextlib.contextmanager
def private_server():
    """Yields the PULSE_SERVER string; it is also set in this process's environment meanwhile."""
    root = tempfile.mkdtemp(prefix="slimm-pw-")
    os.chmod(root, 0o700)
    server = f"unix:{os.path.join(root, 'pulse', 'native')}"
    before = os.environ.get("PULSE_SERVER")
    proc = subprocess.Popen(["dbus-run-session", "--", "bash", "-c", START],
                            env=_private_env(root), stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            start_new_session=True)
    try:
        _await_server(server, proc)
        _refuse_hardware(server)
        os.environ["PULSE_SERVER"] = server
        yield server
    finally:
        if before is None:
            os.environ.pop("PULSE_SERVER", None)
        else:
            os.environ["PULSE_SERVER"] = before
        _stop_group(proc, 10)
        shutil.rmtree(root, ignore_errors=True)
