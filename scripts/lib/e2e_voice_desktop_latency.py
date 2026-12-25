# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Microphone to loudspeaker delay between two real Linux clients, with and without low delay.

Both clients run in the nested compositor on a private PipeWire of their own, so the owner's sound devices are neither opened nor heard.
desktop_latency_probe.c is alice's microphone and listens at bob's loudspeaker in the same PipeWire cycle, which puts both on one clock; it is compiled on first use and needs a C compiler and the PipeWire headers.
The arms take turns, in the other order each round, because a busy computer drifts; what low delay gains is read inside one call, E2E_DELAY_SWITCHES (default 4) times off and on.
Opt in with E2E_ONLY="desktop delay"; E2E_DESKTOP_BUNDLE points at a build with `--dart-define=SLIMM_VOICE_HARNESS=true`, and E2E_DELAY_ARMS, E2E_DELAY_PROFILES, E2E_DELAY_RUNS (default 5) and E2E_DELAY_SECONDS (default 30) narrow the run.
"""
import contextlib
import json
import os
import statistics
import subprocess
import time

import desktop_audio as da
import desktop_latency_dsp as dsp
import e2e_api
import e2e_labels as L
import e2e_netem
import e2e_voice_desktop as vd
import e2e_xp as xp
import make_speech_clip as speech
from e2e_skip import Skip
from private_pulse import private_server

SPEAKER, LISTENER = "vqtalk", "vqhear"
SETTLE = 8
LOW_DELAY = "slimm.voice.low_delay"
MIN_SWITCH_GAIN_MS = 15
MAX_DROPPED_PCT = 3.0

ARMS = {
    "standard": ({}, {}),
    "low-delay": ({LOW_DELAY: True}, {LOW_DELAY: True}),
    "only-speaker": ({LOW_DELAY: True}, {}),
    "only-listener": ({}, {LOW_DELAY: True}),
}


def _env_list(name, default):
    return [v for v in os.environ.get(name, default).split(",") if v]


def build_probe(directory):
    """Compiles the probe into `directory` and returns its path."""
    source = os.path.join(os.path.dirname(os.path.abspath(__file__)), "desktop_latency_probe.c")
    target = os.path.join(directory, "probe")
    flags = subprocess.run(["pkg-config", "--cflags", "--libs", "libpipewire-0.3"],
                           check=True, capture_output=True, text=True).stdout.split()
    subprocess.run(["cc", "-O2", "-o", target, source, *flags], check=True)
    return target


def write_clip(directory):
    """Speech without long pauses, as the raw floats the probe plays."""
    import numpy as np

    samples, _ = speech.build_gapped("A", gap_s=0.6)
    path = os.path.join(directory, "clip.f32")
    np.asarray(samples, "<f4").tofile(path)
    return path


def rounds(arms, runs):
    """The launches in order: every arm once a round, each round in the other direction."""
    names = list(arms)
    return [(n, name) for n in range(runs) for name in (names if n % 2 == 0 else names[::-1])]


def summarize(rows):
    """Median and spread over the launches of each arm and network profile."""
    table = {}
    for row in rows:
        table.setdefault((row["arm"], row["profile"]), []).append(row)
    return {key: {"runs": len(found),
                  "median_ms": statistics.median(r["median_ms"] for r in found),
                  "lowest_ms": min(r["median_ms"] for r in found),
                  "highest_ms": max(r["median_ms"] for r in found),
                  "dropped_pct": statistics.median(r["dropped_pct"] for r in found)}
            for key, found in table.items()}


def problems(table):
    """Speech lost to low delay. Its gain is judged inside one call: launches differ by more than it saves."""
    before, after = (table.get((arm, "clean")) for arm in ("standard", "low-delay"))
    if before and after and after["dropped_pct"] > before["dropped_pct"] + MAX_DROPPED_PCT:
        return [f"low delay loses {after['dropped_pct']}% of the speech"]
    return []


class Pair:
    """Two signed-in clients on one private sound server, and the probe between them."""

    def __init__(self, ctx, label, prefs):
        self.ctx, self.directory = ctx, os.path.join(ctx["directory"], label)
        self.prefs = prefs
        self.apps = []
        os.makedirs(self.directory, exist_ok=True)

    def _launch(self, user, prefs):
        got = e2e_api.Api(self.ctx["server"]).login(user, self.ctx["secret"], device="e2e-desktop")
        tokens = {k: got[k] for k in ("user_id", "access_token", "refresh_token", "access_expires_at")}
        root = da.seed_profile(os.path.join(self.directory, f"xdg-{user}"), self.ctx["server"], tokens,
                               {**vd.arm_prefs("standard", vd.GATE_ON), **prefs})
        app = da.Desktop(self.ctx["bundle"], root, self.ctx["channel"],
                         os.path.join(self.directory, f"{user}.log"), mic=f"mic-{user}", out=f"out-{user}",
                         extra_args=[f"--voice-harness-low-delay-file={self.switch_file(user)}"])
        app.start(self.ctx["compositor"])
        self.apps.append(app)

    def switch_file(self, user):
        return os.path.join(self.directory, f"{user}.low-delay")

    def switch(self, on):
        for user in (SPEAKER, LISTENER):
            with open(self.switch_file(user), "w") as fh:
                fh.write("on" if on else "off")

    def __enter__(self):
        for user in (SPEAKER, LISTENER):
            da._pactl("load-module", "module-null-sink", "media.class=Audio/Source/Virtual",
                      f"sink_name=mic-{user}", "channel_map=mono", "rate=48000")
            da._pactl("load-module", "module-null-sink", f"sink_name=out-{user}", "channel_map=mono",
                      "rate=48000")
        try:
            for user, prefs in zip((SPEAKER, LISTENER), self.prefs):
                self._launch(user, prefs)
            for app in self.apps:
                app.wait_for("SLIMM_HARNESS joined", 150, fail_on=vd.JOIN_FAILED)
                da.assert_isolated(app.app_pids())
        except BaseException:
            self.__exit__()
            raise
        time.sleep(SETTLE)
        return self

    def __exit__(self, *_):
        for app in self.apps:
            app.stop()

    def measure(self, name, seconds):
        """What one recording of `seconds` says about the delay."""
        path = os.path.join(self.directory, f"{name}.probe")
        root = os.path.dirname(os.path.dirname(os.environ["PULSE_SERVER"].removeprefix("unix:")))
        env = {**os.environ, "PIPEWIRE_RUNTIME_DIR": root, "XDG_RUNTIME_DIR": root}
        probe = subprocess.Popen([self.ctx["probe"], self.ctx["clip"], path, str(seconds)], env=env)
        try:
            time.sleep(1)
            for source, target in (("slimm-latency-probe:mic", f"mic-{SPEAKER}:input_MONO"),
                                   (f"out-{LISTENER}:monitor_MONO", "slimm-latency-probe:spk")):
                subprocess.run(["pw-link", source, target], env=env, check=True)
            probe.wait(timeout=seconds + 30)
        finally:
            if probe.poll() is None:
                probe.terminate()
                probe.wait(timeout=10)
        mic, spk, missed = dsp.read_probe(path)
        os.remove(path)
        row = dsp.analyze(mic, spk)
        assert row["n"], f"{name}: nothing said at the microphone came out of the loudspeaker"
        return {**row, "missed_cycles": missed, "load": round(os.getloadavg()[0], 1)}


def _arms(ctx, arms, profiles, runs, seconds):
    rows = []
    for number, name in rounds(arms, runs):
        with private_server(), Pair(ctx, f"{name}-{number}", arms[name]) as pair:
            for profile in profiles:
                e2e_netem.apply(profile)
                time.sleep(3)
                row = {"arm": name, "round": number, "profile": profile, **pair.measure(profile, seconds)}
                rows.append(row)
                print(f"  {row}", flush=True)
            e2e_netem.clear()
    return rows


def _switched_in_a_call(ctx, pairs, seconds):
    """Low delay off and on, `pairs` times in one call: the delay follows and the voice never stops."""
    rows = []
    with private_server(), Pair(ctx, "switched", ({}, {})) as pair:
        for number in range(pairs):
            row = {}
            for name in ("off", "on"):
                pair.switch(name == "on")
                time.sleep(SETTLE)
                row[name] = pair.measure(f"{name}-{number}", seconds)
            rows.append(row)
            print(f"  switched in a call: {row}", flush=True)
        for app in pair.apps:
            assert app.proc.poll() is None, "a client died when low delay was switched"
    return rows


def switch_problems(rows):
    """Why switching during a call did not do what it promises."""
    found = []
    gain = statistics.median(r["off"]["median_ms"] - r["on"]["median_ms"] for r in rows)
    if gain < MIN_SWITCH_GAIN_MS:
        found.append(f"switching low delay on in a call gains {gain:.0f} ms, less than {MIN_SWITCH_GAIN_MS}")
    lost = {name: statistics.median(r[name]["dropped_pct"] for r in rows) for name in ("off", "on")}
    if lost["on"] > lost["off"] + MAX_DROPPED_PCT:
        found.append(f"low delay in a call loses {lost['on']}% of the speech")
    return found


def run_if_selected(server, secret, admin_api):
    if "desktop delay" not in os.environ.get("E2E_ONLY", ""):
        print("  skipped: set E2E_ONLY='desktop delay' to run it")
        raise Skip
    bundle = os.path.abspath(os.environ.get("E2E_DESKTOP_BUNDLE") or vd.BUNDLE)
    assert os.path.exists(os.path.join(bundle, "slimm_app")), f"no desktop build at {bundle}"
    e2e_netem.ensure_image()
    for user in (SPEAKER, LISTENER):
        xp.e2e_browsers.register(server, admin_api, user, secret)
    directory = xp.out_dir("desktop-delay")
    arms = {name: ARMS[name] for name in _env_list("E2E_DELAY_ARMS", ",".join(ARMS))}
    seconds = int(os.environ.get("E2E_DELAY_SECONDS", "30"))
    owner_before = da.default_devices()
    with contextlib.ExitStack() as cleanup:
        cleanup.callback(e2e_netem.clear)
        compositor = cleanup.enter_context(da.nested_compositor(os.path.join(directory, "kwin.log")))
        ctx = {"server": server, "secret": secret, "bundle": bundle, "directory": directory,
               "channel": admin_api.channel_named(L.VOICE_CHANNEL)["id"], "compositor": compositor,
               "probe": build_probe(directory), "clip": write_clip(directory)}
        rows = _arms(ctx, arms, _env_list("E2E_DELAY_PROFILES", "clean,loss5-jitter30"),
                     int(os.environ.get("E2E_DELAY_RUNS", "5")), seconds)
        switched = _switched_in_a_call(ctx, int(os.environ.get("E2E_DELAY_SWITCHES", "4")), seconds)
    table = summarize(rows)
    for (arm, profile), row in sorted(table.items(), key=lambda kv: kv[0][::-1]):
        print(f"  {profile:15} {arm:14} {row}")
    with open(os.path.join(directory, "desktop-delay.json"), "w") as fh:
        json.dump({"rows": rows, "switched": switched}, fh, indent=1)
    assert da.default_devices() == owner_before, "the owner's default audio devices changed"
    found = problems(table) + switch_problems(switched)
    assert not found, "; ".join(found)
