# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Reads the time that the lab's camera pattern spells, wherever and at whatever size it is in a picture."""
import numpy as np

COLUMNS = 16


def paint(draw, x, y, size, who, clock):
    """Draws a pattern with PIL. The page (page_media.js) and the camera of the Mac and the iPhone draw the same."""
    bits = who << 14 | clock
    for column in range(COLUMNS):
        on = bits >> (COLUMNS - 1 - column) & 1
        for row, white in enumerate((column % 2 == 0, on, not on, column % 2 == 1)):
            draw.rectangle((x + column * size, y + row * size, x + (column + 1) * size - 1, y + (row + 1) * size - 1), fill="white" if white else "black")


def read(image):
    """Every pattern in the picture: whose it is, the sender's clock in steps of 10 ms (0 to 16383) and where it was."""
    grey = np.asarray(image.convert("L")).astype(np.int16)
    found, y = {}, 2
    while y < grey.shape[0] - 8:
        for left, size in _rows_of_blocks(grey[y] > 128):
            value = _decode(grey, left, y, size)
            if value is not None:
                found.setdefault(value, {"who": value >> 14, "clock": value & 16383, "x": float(left), "y": y, "size": float(size)})
        y += 3
    return list(found.values())


def _rows_of_blocks(row):
    turns = np.flatnonzero(row[1:] != row[:-1]) + 1
    if len(turns) < COLUMNS - 1:
        return []
    wide = np.lib.stride_tricks.sliding_window_view(np.diff(turns), COLUMNS - 2)
    size = wide.mean(1)
    even = np.abs(wide - size[:, None]).max(1) <= np.maximum(1.5, size * 0.2)
    return [(turns[i] - size[i], size[i]) for i in np.flatnonzero(even & (size >= 4))]


def _decode(grey, left, y, size):
    xs = (left + size * (np.arange(COLUMNS) + 0.5)).astype(int)
    if xs[0] < 0 or xs[-1] >= grey.shape[1]:
        return None
    # The row found is somewhere in the first line of blocks, so its lower edge is searched from there.
    for down in np.arange(0.1, 1.01, 0.15):
        ys = (y + size * (down + np.arange(3) + 0.35)).astype(int)
        if ys[-1] >= grey.shape[0]:
            return None
        first, second, last = (grey[row][xs] > 128 for row in ys)
        if (first != second).all() and (last == (np.arange(COLUMNS) % 2 == 1)).all() and grey[y][xs[0]] > 128:
            return int("".join("1" if bit else "0" for bit in first), 2)
    return None


def age(clock, now):
    """Seconds between the picture being drawn and `now`."""
    late = ((now * 100 - clock) % 16384) / 100
    return late if late < 150 else 0.0  # Slightly in the future: the moment a picture was taken is only known to its length.


def dark(image, place):
    """Whether nothing but black is left where a pattern was."""
    size = place["size"]
    box = (place["x"], place["y"], place["x"] + COLUMNS * size, place["y"] + 3 * size)
    part = np.asarray(image.convert("L").crop([int(v) for v in box]))
    return bool(part.mean() < 30 and part.std() < 12)
