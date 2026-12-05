# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Whether a file has the shape of a blob the server sealed, judged without the data key.

A sealed file is a 40 byte header (the magic, then a 32 byte salt) followed by chunks of up to
64 KiB of plaintext, each stored with a 16 byte tag. Only the server can open one, but a file cut
short, overwritten with something else or emptied fails this shape check.
"""
from pathlib import Path

MAGIC = b"SLMBLOB\x01"
HEADER_BYTES = 40
CHUNK_BYTES = 64 * 1024
TAG_BYTES = 16
SEALED_CHUNK_BYTES = CHUNK_BYTES + TAG_BYTES


def size_is_possible(size):
    """Whether `size` is 40 + plain + 16 * max(1, ceil(plain / 65536)), so an empty blob has one tag."""
    body = size - HEADER_BYTES
    full, tail = divmod(body, SEALED_CHUNK_BYTES)
    if body < TAG_BYTES:
        return False
    if tail == 0:
        return full >= 1
    if tail == TAG_BYTES:
        return full == 0
    return tail > TAG_BYTES


def problem(path):
    """Why the file at `path` is not a well-formed sealed blob, or None when it is."""
    try:
        size = Path(path).stat().st_size
        with open(path, "rb") as handle:
            head = handle.read(len(MAGIC))
    except OSError as error:
        return f"cannot be read: {error.strerror or error}"
    if head != MAGIC:
        return "does not start with the sealed blob header"
    if not size_is_possible(size):
        return f"has {size} bytes, which no sealed blob can"
    return None
