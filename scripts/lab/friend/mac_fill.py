# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Typing into a field when two clicks gave it no cursor in the tree. Each way is proven by what then stands in the field, and the way that worked is told."""
import time

from PIL import ImageChops

from driver import NotSeen, tidy

TABS = 8


def box(spot):
    return round(spot["x"]), round(spot["y"]), round(spot["x"] + spot["w"]), round(spot["y"] + spot["h"])


def wrote(before, after):
    """Whether something wider than a blinking cursor changed."""
    changed = ImageChops.difference(before.convert("L"), after.convert("L")).point(lambda v: 255 if v > 40 else 0).getbbox()
    return bool(changed) and changed[2] - changed[0] > 5


def typed(friend, text, secret, delay, spot):
    """Types where the keys now go; tells whether it arrived in this field, and what was seen."""
    before = friend.picture().crop(box(spot))
    friend.do_type(text, delay)
    time.sleep(0.5)
    if not wrote(before, friend.picture().crop(box(spot))):
        return False, "the field looks as before"
    if secret:
        return True, ""
    held = friend.copied()
    return tidy(held) == tidy(text), f"the field copied out holds {held!r}"


def walked(friend, text, secret, delay, spot):
    """Tab from field to field, as a person at the keyboard does; a field that already holds something is left alone."""
    for tabs in range(1, TABS + 1):
        friend.do_key("Tab")
        time.sleep(0.3)
        if friend.copied(deselect=False):
            continue
        done, seen = typed(friend, text, secret, delay, spot)
        if done:
            return True, f"after {tabs} times Tab"
        friend.do_key("Control+a")
        friend.do_key("Backspace")
    return False, f"not reached with {TABS} times Tab"


def without_cursor(friend, text, secret, delay, what, told):
    spot = friend.locate(**what)
    tried = []

    def focused_by_reader():
        friend.focus_by_reader(spot)
        time.sleep(0.5)
        return typed(friend, text, secret, delay, spot)

    ways = [("two clicks", lambda: typed(friend, text, secret, delay, spot)), ("the screen reader's focus", focused_by_reader)]
    if not any(c.isspace() for c in text):  # A space would press the button that Tab stops at.
        ways.append(("the Tab key", lambda: walked(friend, text, secret, delay, spot)))
    for way, act in ways:
        done, seen = act()
        if done:
            return {"by": "blind", "cursor by": way, "told": told, "failed before": tried}
        tried.append(f"{way}: {seen}")
    raise NotSeen(f"{told}; {'; '.join(tried)}")
