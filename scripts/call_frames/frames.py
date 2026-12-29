#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Reads what the probe media server received (PROBE_DUMP) and proves every frame opens only with a key.

A frame that opens with no known key counts as clear, so an unknown failure fails the check rather than passing it.
Usage: frames.py <dump> <key material>...   Needs the `cryptography` package.
"""
import collections
import hashlib
import hmac
import json
import struct
import sys

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

SALT = b"LKFrameEncryptionKey"


def records(path):
    data, at = open(path, "rb").read(), 0
    while at + 13 <= len(data):
        kind, stamp, size = struct.unpack_from(">cQI", data, at)
        yield kind, stamp / 1e6, data[at + 13:at + 13 + size]
        at += 13 + size


def rtp(packet):
    """(ssrc, payload type, seq, timestamp, marker, payload without padding)"""
    first, second, seq, stamp, ssrc = struct.unpack_from(">BBHII", packet)
    at = 12 + 4 * (first & 15)
    if first & 16:
        at += 4 + 4 * struct.unpack_from(">H", packet, at + 2)[0]
    end = len(packet) - (packet[-1] if first & 32 else 0)
    return ssrc, second & 127, seq, stamp, second >> 7, packet[at:max(at, end)]


def vp8(payload):
    """(starts a frame, payload after the VP8 descriptor)"""
    at, first = 1, payload[0]
    if first & 128:
        more = payload[at]
        at += 1
        if more & 128:
            at += 2 if payload[at] & 128 else 1
        at += bool(more & 64) + bool(more & 48)
    return bool(first & 16) and not first & 7, payload[at:]


def h264(payloads):
    """Annex B as libwebrtc's receiver rebuilds it, and where the readable start of the frame ends."""
    out, start = b"", b"\0\0\0\1"
    for p in payloads:
        kind = p[0] & 31
        if kind == 24:
            at = 1
            while at + 2 <= len(p):
                size = struct.unpack_from(">H", p, at)[0]
                out += start + p[at + 2:at + 2 + size]
                at += 2 + size
        elif kind == 28:
            if p[1] & 128:
                out += start + bytes([p[0] & 0xE0 | p[1] & 31])
            out += p[2:]
        else:
            out += start + p
    return out


def h264_clear(data):
    at = data.find(b"\0\0\1")
    while at >= 0 and at + 3 < len(data):
        if data[at + 3] & 31 in (1, 5):
            return at + 5
        at = data.find(b"\0\0\1", at + 3)
    return 0


def unescape(data):
    return data.replace(b"\0\0\3", b"\0\0")


def hkdf(secret):
    """LiveKit's HKDF: its salt, 128 zero bytes as info, 16 bytes out."""
    start = hmac.digest(SALT, secret, "sha256")
    return hmac.digest(start, bytes(128) + b"\1", "sha256")[:16]


class Keys:
    def __init__(self, materials):
        self.known = {}
        for m in materials:
            self.known[m] = AESGCM(hkdf(m.encode()))
            self.known[f"{m} (pbkdf2)"] = AESGCM(hashlib.pbkdf2_hmac("sha256", m.encode(), SALT, 100000, 16))
        self.last = None

    def open(self, frame, clear):
        """(key material, key index, nonce, plain) or None"""
        head, body = frame[:clear], frame[clear:]
        if len(body) < 30 or body[-2] != 12:
            return None
        nonce = body[-14:-2]
        likely = [self.last] if self.last else []
        for name in [*likely, *self.known]:
            key = self.known[name]
            try:
                plain = key.decrypt(nonce, body[:-14], head)
                self.last = name
                return name, body[-1], nonce, plain
            except InvalidTag:
                continue
        return None


def assemble(packets, mime):
    """[(time, frame bytes, readable bytes, whole)] of one stream, in order."""
    if mime.startswith("audio"):
        return [(t, p, 1, True) for t, _, _, _, p in packets if p]
    frames, by_stamp = [], collections.OrderedDict()
    numbers = {p[1] for p in packets}
    for packet in packets:
        by_stamp.setdefault(packet[2], {})[packet[1]] = packet
    for group in by_stamp.values():
        base = next(iter(group))
        order = sorted(group, key=lambda s: (s - base + 32768) & 65535)
        run = [group[s] for s in order if group[s][4]]
        if not run:
            continue
        whole = (order[-1] - order[0]) & 65535 == len(order) - 1 and bool(run[-1][3])
        payloads = [p[4] for p in run]
        if "vp8" in mime:
            parts = [vp8(p) for p in payloads]
            data = b"".join(d for _, d in parts)
            clear = 3 if data[:1] and data[0] & 1 else 10
            frames.append((run[0][0], data, clear, whole and parts[0][0]))
        elif "h264" in mime:
            data = h264(payloads)
            clear = h264_clear(data)
            # H.264 does not mark its first packet, so one missing just before may have been it.
            begins = (order[0] - 1) & 65535 in numbers or run[0] is packets[0]
            frames.append((run[0][0], data[:clear] + unescape(data[clear:]), clear, whole and begins))
        else:
            # A codec this cannot take apart cannot be shown to be encrypted, so it counts as clear.
            frames.append((run[0][0], b"".join(payloads), 0, True))
    return frames


def repeats(packets, primary):
    """Whether this stream only repeats others: each packet is a number and then the packet that had it."""
    full = [p[4] for p in packets if p[4]]
    return sum((struct.unpack(">H", p[:2])[0], p[2:]) in primary for p in full if len(p) > 2) >= len(full) / 2


def rejoined(streams, mimes, primary):
    """Puts packets that arrived only as repairs back into the picture stream they are from; returns how many."""
    owner, count = collections.defaultdict(set), 0
    for ssrc, packets in streams.items():
        for p in packets:
            if p[4]:
                owner[(p[1], p[4])].add(ssrc)
    for ssrc, packets in list(streams.items()):
        if "video" in mimes.get(ssrc, "") and "rtx" not in mimes[ssrc] or not repeats(packets, primary):
            continue
        again = [(t, struct.unpack(">H", p[:2])[0], stamp, marker, p[2:]) for t, _, stamp, marker, p in packets if len(p) > 2]
        votes = collections.Counter(o for p in again for o in owner.get((p[1], p[4]), ()) if o != ssrc)
        if not votes:
            continue
        home = streams[votes.most_common(1)[0][0]]
        there = {(p[1], p[2]) for p in home}
        missing = {(p[1], p[2]): p for p in again if (p[1], p[2]) not in there and (p[1], p[4]) not in primary}
        home.extend(missing.values())
        home.sort(key=lambda p: p[0])
        count += len(missing)
    return count


def ends_sealed(data):
    """Whether what arrived of an incomplete frame ends as a sealed one does: nonce length 12, then a key slot."""
    return len(data) >= 30 and data[-2] == 12 and data[-1] < 16


def likeliest(packets, keys):
    """The codec that opens most frames of a stream the server never named, such as a backup codec."""
    def opened(mime):
        return sum(keys.open(data, clear) is not None for _, data, clear, whole in assemble(packets, mime) if whole)
    return max(("video/vp8", "video/h264", "audio/unnamed"), key=opened)


def report(path, materials):
    keys, mimes, streams, repairs, sent = Keys(materials), {}, collections.defaultdict(list), {}, set()
    types = {}
    for kind, t, body in records(path):
        if kind == b"B":
            ssrc, mime = body.decode().split(" ", 1)
            mimes[int(ssrc)] = mime.lower()
        elif len(body) >= 12:
            ssrc, types[ssrc], seq, stamp, marker, payload = rtp(body)
            streams[ssrc].append((t, seq, stamp, marker, payload))
    rows, nonces = [], collections.Counter()
    by_type = {types[ssrc]: mime for ssrc, mime in mimes.items() if ssrc in types}
    primary = {(p[1], p[4]) for packets in streams.values() for p in packets if p[4]}
    back = rejoined(streams, mimes, primary)
    for ssrc, packets in streams.items():
        mime = mimes.get(ssrc)
        if mime is None and not repeats(packets, primary):
            mime = by_type.get(types[ssrc]) or likeliest(packets, keys)
        if mime is None or "rtx" in mime:
            repairs[ssrc] = [p for p in packets if p[4]]
            continue
        sent.update((p[1], p[4]) for p in packets)
        row = {"ssrc": ssrc, "codec": mime, "sealed": 0, "clear": 0, "torn": 0, "torn_end_open": 0, "keys": {}, "start": round(packets[0][0], 3)}
        first_clear = last_clear = None
        for t, data, clear, whole in assemble(packets, mime):
            if not whole:
                row["torn"] += 1
                last = [p for p in packets if p[0] >= t and p[4] and data.endswith(p[4][-16:])]
                row["torn_end_open"] += bool(last and last[0][3] and not ends_sealed(data))
                continue
            got = keys.open(data, clear)
            if got is None:
                row["clear"] += 1
                first_clear, last_clear = first_clear or t, t
                row.setdefault("example", data[:24].hex())
            else:
                row["sealed"] += 1
                name = f"{got[0]}@{got[1]}"
                row["keys"][name] = row["keys"].get(name, 0) + 1
                nonces[(got[0], got[2])] += 1
        if first_clear:
            row["clear_from_s"], row["clear_to_s"] = (round(x - packets[0][0], 2) for x in (first_clear, last_clear))
        rows.append(row)
    # A repair packet is the number of the packet it repeats and then that packet; one whose first copy got lost is judged here.
    unknown, rescued = {}, 0
    for ssrc, packets in repairs.items():
        lost = [(t, struct.unpack(">H", p[:2])[0], stamp, marker, p[2:]) for t, _, stamp, marker, p in packets if len(p) > 2]
        lost = [p for p in lost if (p[1], p[4]) not in sent]
        judged = assemble(lost, likeliest(lost, keys)) if lost else []
        opened = sum(whole and keys.open(data, clear) is not None for _, data, clear, whole in judged)
        rescued += opened
        if len(judged) > opened:
            unknown[str(ssrc)] = len(judged) - opened
    return {"streams": rows, "repairs": sum(map(len, repairs.values())), "rescued": rescued + back, "unknown_packets": unknown,
            "nonces_used_twice": sum(1 for n in nonces.values() if n > 1)}


def verdict(found):
    """Why this dump does not prove an encrypted call, empty when it does."""
    wrong = [f"{r['codec']} {r['ssrc']}: {r['clear']} frames in clear" for r in found["streams"] if r["clear"]]
    wrong += [f"{r['codec']} {r['ssrc']}: {r['torn']} of {r['torn'] + r['sealed']} frames could not be read"
              for r in found["streams"] if r["torn"] > 2 + 0.01 * r["sealed"]]
    wrong += [f"{r['codec']} {r['ssrc']}: {r['torn_end_open']} incomplete frames do not end as sealed ones"
              for r in found["streams"] if r["torn_end_open"]]
    if found["unknown_packets"]:
        wrong.append(f"frames that came only as repairs and do not open: {found['unknown_packets']}")
    if not sum(r["sealed"] for r in found["streams"]):
        wrong.append("no encrypted frame arrived, so nothing was proven")
    if found["nonces_used_twice"]:
        wrong.append(f"{found['nonces_used_twice']} nonces used twice with one key")
    return wrong


if __name__ == "__main__":
    result = report(sys.argv[1], sys.argv[2:])
    print(json.dumps(result, indent=1))
    problems = verdict(result)
    print("\n".join(["FAILED", *problems]) if problems else "every frame was encrypted")
    sys.exit(bool(problems))
