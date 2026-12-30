#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A copy of the Mac app with observer.m inside, signed anew. The app itself is not touched.

    mac_copy.py APP TO
"""
import shutil
import struct
import subprocess
import sys
from pathlib import Path

LOAD_DYLIB, SEGMENT_64, FAT, THIN_64 = 0xC, 0x19, 0xCAFEBABE, 0xFEEDFACF
HEADER = 32
INSIDE = "@executable_path/../Frameworks/lab.dylib"


def _slices(data):
    """Where each processor's own program begins."""
    if struct.unpack_from(">I", data)[0] != FAT:
        return [0]
    return [struct.unpack_from(">I", data, 8 + 20 * n + 8)[0] for n in range(struct.unpack_from(">I", data, 4)[0])]


def loads(data, path=INSIDE):
    """The program with one more library in its list, written into the empty space that every header has behind it."""
    data, name = bytearray(data), path.encode() + b"\0"
    long = (24 + len(name) + 7) // 8 * 8
    for at in _slices(data):
        magic, count, size = struct.unpack_from("<I12xII", data, at)
        if magic != THIN_64:
            raise ValueError(f"no program for 64 bits at {at}")
        place, room = at + HEADER, len(data)
        for _ in range(count):
            kind, step = struct.unpack_from("<II", data, place)
            for section in range(struct.unpack_from("<I", data, place + 64)[0] if kind == SEGMENT_64 else 0):
                offset = struct.unpack_from("<I", data, place + 72 + 80 * section + 48)[0]
                room = min(room, offset or room)
            place += step
        if HEADER + size + long > room or any(data[place : place + long]):
            raise ValueError("no space left in the header")
        struct.pack_into("<IIIIII", data, place, LOAD_DYLIB, long, 24, 2, 0x10000, 0x10000)
        data[place + 24 : place + 24 + len(name)] = name
        struct.pack_into("<II", data, at + 16, count + 1, size + long)
    return bytes(data)


def _run(*command):
    done = subprocess.run([str(c) for c in command], capture_output=True, timeout=300)
    if done.returncode:
        raise RuntimeError(f"{' '.join(str(c) for c in command[:3])}: {done.stderr.decode(errors='replace')[-600:]}")
    return done.stdout


def make(app, to):
    app, to = Path(app), Path(to)
    shutil.rmtree(to, ignore_errors=True)
    to.parent.mkdir(parents=True, exist_ok=True)
    _run("cp", "-Rc", app, to)
    program, library, rights = to / "Contents/MacOS/slimm_app", to / "Contents/Frameworks/lab.dylib", to.with_suffix(".rights.plist")
    rights.write_bytes(_run("codesign", "-d", "--entitlements", "-", "--xml", app))
    _run("clang", "-dynamiclib", "-fobjc-arc", "-arch", "arm64", "-arch", "x86_64", "-mmacosx-version-min=12.0", "-install_name", INSIDE, "-framework", "Cocoa",
         "-o", library, Path(__file__).with_name("observer.m"))
    _run("codesign", "--remove-signature", program)
    program.write_bytes(loads(program.read_bytes()))
    _run("codesign", "--force", "--sign", "-", library)
    _run("codesign", "--force", "--sign", "-", "--entitlements", rights, to)
    _run("codesign", "--verify", "--strict", to)
    return to


if __name__ == "__main__":
    print(make(*sys.argv[1:3]))
