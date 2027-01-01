# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Known voices, and what of them arrives at the other side."""
import json
import subprocess
import sys

from .friend import HELPERS

sys.path.insert(0, str(HELPERS))


def sentence(recorder, seed, kind):
    """A sentence of one's own, from a seed, as a file. Made before anything is recorded: on a busy Mac this alone can take most of a minute."""
    path = recorder.private / f"say-{seed}.wav"
    subprocess.run([sys.executable, str(HELPERS / "voices.py"), str(path), str(seed), str(kind)], check=True, timeout=90)
    return path


def speak(friend, path):
    """Into the call. Tells when it began."""
    return friend.ask("say", path=str(path))


STILL = 1.5  # Seconds without a new picture that a person calls frozen.


def judge(looks, live=True):
    """moving, frozen, black or none, from one watching. `live`: the pattern tells real time, so its delay means something."""
    seen = [look for look in looks if look["clock"] is not None]
    dark = sum(look["dark"] for look in looks)
    told = {"looks": len(looks), "not_seen": len(looks) - len(seen), "one_look_s": round((looks[-1]["t"] - looks[0]["t"]) / max(1, len(looks) - 1), 2)}
    if len(seen) < len(looks) / 2:
        return {"picture": "black" if dark > len(looks) / 2 else "none", **told}
    still = longest = 0
    for before, now in zip(seen, seen[1:]):
        still = still + now["t"] - before["t"] if now["clock"] == before["clock"] else 0
        longest = max(longest, still)
    told["longest_still_s"] = round(longest, 2)
    if live:
        told["delay_s"] = sorted(look["age"] for look in seen)[len(seen) // 2]
    return {"picture": "frozen" if longest >= STILL else "moving", **told}


CLIPS = {"plain": ("plain.wav", "audio/wav"), "Ogg with Vorbis": ("vorbis.ogg", "audio/ogg"), "Ogg with Opus": ("opus.ogg", "audio/ogg"),
         "plain again": ("plain.wav", "audio/wav")}  # The same words in all; the last tells a first play from a kind of file.


def clip_trouble(lines):
    """What the app wrote about a clip it could not play, with the two lines after, where the reason stands."""
    found = [at for at, line in enumerate(lines) if "A soundboard clip could not play" in line or "play_failed" in line]
    return [line[-300:] for at in found[-4:] for line in lines[at : at + 3]]


def clip_heard(folder):
    """How well the words of CLIPS are found in what was heard, 0 to 1; over 0.6 they are there."""
    import voices
    import wave
    import numpy as np
    with wave.open(str(HELPERS / "sounds/plain.wav")) as file:
        clip = np.frombuffer(file.readframes(file.getnframes()), "<i2").astype(np.float32) / 32768
    ears = voices.load(folder, "ears")[0]
    if len(ears) < voices.FRAME:
        return 0.0
    first, last = voices.phrases(clip, 16000)[0]
    return round(voices.by_pieces(voices.spectrum(clip[int(first * 16000) : int(last * 16000)]), voices.spectrum(ears), latest=1000), 2)


def verdict(sentence, cut):
    """clear, choppy or lost; `cut` when it was said while one of the two had no network."""
    begin, end = sentence["t"], sentence["t"] + sentence["long"]
    if cut and end > cut[0] and begin < (cut[1] or end):
        return "cut"
    if not sentence["heard"]:
        return "lost"
    return "choppy" if sentence["score"] < 0.55 or sentence["gaps_ms"] else "clear"


SILENT_DB, LOUD = -80, 1000  # Of a recording with nothing in it, and of 32767 for what an app hands to its loudspeaker.


UNSAID = "nothing that was said is on the speaker's own recording, so nothing was measured"


def unrecorded(sentences, handed):
    """Marks what a listener's recording cannot hold: it is empty, yet the app handed sound to the loudspeaker then. `handed`: begin, end, level."""
    for sentence in sentences:
        if sentence["verdict"] != "lost" or sentence.get("level_db", 0) >= SILENT_DB:
            continue
        level = max((level for begin, end, level in handed if begin < sentence["t"] + sentence["long"] + 4 and end > sentence["t"]), default=0)
        if level >= LOUD:
            sentence["verdict"], sentence["handed_level"] = "unrecorded", level


def report(recorder, names, part, cut=None, handed=None):
    """After recording stopped: what each heard of the other in this `part` of the run. `ok` when every sentence was recognised.
    `handed` asks a listener what its app gave the loudspeaker, for a device whose recording cannot hold a call's sound; None where it can."""
    import voices
    table = voices.table(recorder.folder, names, part)
    missing = table.pop("recording_missing_s")
    told, good = {}, True
    for pair, sentences in table.items():
        for sentence in sentences:
            sentence["verdict"] = verdict(sentence, cut)
        listener = pair.split(">")[1]
        if handed and any(s["verdict"] == "lost" and s.get("level_db", 0) < SILENT_DB for s in sentences) and (gave := handed(listener)) is not None:
            unrecorded(sentences, gave)
        verdicts, delays = [s["verdict"] for s in sentences], [s["delay_ms"] for s in sentences if s.get("heard")]
        good = good and bool(sentences) and "lost" not in verdicts
        told[pair] = f"{len(delays)} of {len(sentences)} recognised, {verdicts.count('clear')} clear" + (f", after {min(delays)} to {max(delays)} ms" if delays else "")
        if levels := [s["handed_level"] for s in sentences if s["verdict"] == "unrecorded"]:
            told[pair] += (f"; {len(levels)} NOT recognised: the recording of this device holds no call sound, the only proof is that the app's WebRTC"
                           f" handed incoming sound to its loudspeaker (peak {max(levels)} of 32767)")
        if shares := [s["length_share"] for s in sentences if "length_share" in s]:
            told[pair] += f"; {len(shares)} arrived whole but {'fast' if min(shares) < 1 else 'slow'}, in {min(shares):.0%} of the time said"
        if not sentences:
            told[pair] = UNSAID
    lacks = {who: gone for who, gone in missing.items() if max(gone.values(), default=0) > 0.3}
    with (recorder.folder / "sound.jsonl").open("a") as out:
        out.write(json.dumps({"part": part, "recording_missing_s": missing, "pairs": table}) + "\n")
    for name in names:
        voices.pack(recorder.folder / name / "sound" / part)
    return {"ok": good, **told, **({"recordings lack s": lacks} if lacks else {})}
