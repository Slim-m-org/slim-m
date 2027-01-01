# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A person's hand on a Mac with an American keyboard: every letter is the key it is printed on, with Shift where a person needs it."""
import time

PLAIN = dict(zip("asdfhgzxcv", range(10))) | {"b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
                                              "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, " ": 49, "`": 50}
SHIFTED = dict(zip('!@#$%^&*()_+{}|:"<>?~', "1234567890-=[]\\;',./`"))
NAMED = {"Enter": 36, "Tab": 48, "Backspace": 51, "Escape": 53, "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126}
HOLD = {"Command": 55, "Shift": 56, "Alt": 58, "Ctrl": 59}
OTHER = 0  # Any key does for a character that is on none; the character itself goes along.


def strokes(text):
    """For each character: the key, whether Shift is held, and the character itself when no key has it."""
    for char in text:
        base = SHIFTED.get(char, char.lower())
        if char == "\n":
            yield NAMED["Enter"], False, None
        elif base in PLAIN and (char.isascii()):
            yield PLAIN[base], char != base, None
        else:
            yield OTHER, False, char


def combination(name):
    """Control+v of the other platforms is Command+v on a Mac. Gives the held keys and the last one."""
    *held, last = name.split("+")
    return tuple({"Control": "Command", "Meta": "Command", "RealControl": "Ctrl"}.get(k, k) for k in held), NAMED.get(last) if last in NAMED else PLAIN[last.lower()]


class Hand:
    def __init__(self, api):
        self.api = api

    def click(self, x, y, right=False, hold=0.05, move=True):
        if move:
            self.api.pointer("move", x, y)
            time.sleep(0.05)
        self.api.pointer("down", x, y, right)
        time.sleep(hold)
        self.api.pointer("up", x, y, right)

    def press(self, code, held=(), text=None):
        for n, name in enumerate(held):
            self.api.key(HOLD[name], True, held[: n + 1])
        self.api.key(code, True, held, text)
        time.sleep(0.01)
        self.api.key(code, False, held, text)
        for n, name in reversed(list(enumerate(held))):
            self.api.key(HOLD[name], False, held[:n])

    def type(self, text, delay):
        for code, shift, char in strokes(text):
            self.press(code, ("Shift",) if shift else (), char)
            time.sleep(delay)
