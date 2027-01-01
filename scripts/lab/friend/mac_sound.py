# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The Mac friend's mouth and ears: two silent loopback devices (mac_setup.sh sound). What is played into the one is the
microphone of every app, what apps play goes into the other. Only this friend uses them; the browser friend has its own inside the page."""
import json
import subprocess
import sys
import threading
import time

RATE = 16000
CHUNK = RATE * 2 // 50
MOUTH, EARS = "BlackHole 2ch", "BlackHole 16ch"
CHANNELS = {MOUTH: 2, EARS: 16}


def mix(device):
    """A sound of one channel need not land on the first two of a wide device, so all of them are listened to. Each at half, as two were before."""
    return ["remix", "-m", ",".join(f"{channel}v0.5" for channel in range(1, CHANNELS.get(device, 2) + 1))]
# sox keeps 4 times this for a device and throws away what does not fit: with 1024 the 16 channels had 1.3 ms.
BUFFER = 262144


class Recording:
    """Reads a device until it is told to stop, and keeps the time of the first sample."""

    def __init__(self, device, path, command=None):
        self.path, self.start, self.count, self.last = path, None, 0, 0
        command = command or ["sox", "-q", "--buffer", str(BUFFER), "-t", "coreaudio", device, "-t", "raw", "-r", str(RATE), "-e", "signed", "-b", "16", "-c", "1", "-", *mix(device)]
        self.process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.thread = threading.Thread(target=self._drain, daemon=True)
        self.thread.start()

    def _drain(self):
        with self.path.open("wb") as out:
            while data := self.process.stdout.read(CHUNK):
                out.write(data)
                self.count += len(data) // 2
                self.last = time.time()
                # Pieces come late now and then but never early, so the earliest reckoning is the right one.
                begin = self.last - self.count / RATE
                self.start = begin if self.start is None else min(self.start, begin)

    def stop(self):
        self.process.terminate()
        self.process.wait()
        self.thread.join(5)


def settle(voices):
    """A sentence that sox could not play looks like one nobody heard, so the log has to tell them apart."""
    for voice in voices:
        if voice.poll() not in (None, 0):
            print(f"sox ended with {voice.returncode} instead of saying {voice.args[2]}", file=sys.stderr, flush=True)
    return [voice for voice in voices if voice.poll() is None]


class Sound:
    def __init__(self):
        self.recordings, self.folder, self.voices = {}, None, []

    def say(self, path):
        self.voices = settle(self.voices)
        self.voices.append(subprocess.Popen(["sox", "-q", path, "-t", "coreaudio", MOUTH, "gain", "-3"], stdout=subprocess.DEVNULL))
        return time.time()

    def record(self, folder):
        self.stop()
        folder.mkdir(parents=True, exist_ok=True)
        self.folder = folder
        self.recordings = {name: Recording(device, folder / f"{name}.s16") for name, device in (("ears", EARS), ("mouth", MOUTH))}

    def stop(self):
        self.voices = settle(self.voices)
        facts = {"rate": RATE, "starts": {}, "missing_s": {}}
        for name, recording in self.recordings.items():
            recording.stop()
            if recording.start is None:
                raise RuntimeError(f"nothing could be recorded from the {name}")
            facts["starts"][name] = recording.start
            facts["missing_s"][name] = round(recording.last - recording.start - recording.count / RATE, 3)
        if self.recordings:
            (self.folder / "sound.json").write_text(json.dumps(facts))
        self.recordings = {}
        return facts["starts"]
