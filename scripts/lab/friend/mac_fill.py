# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Typing into a field of the Mac app, whose tree tells neither of the cursor nor of the text: click, type, copy it out. Where a click gave no cursor, Tab goes from field to field."""
import time

from PIL import ImageChops

import eyes
from driver import NotSeen, tidy

TABS = 8
PACE = 0.05
SEEN_WITHIN = 3


def box(spot):
    return round(spot["x"]), round(spot["y"]), round(spot["x"] + spot["w"]), round(spot["y"] + spot["h"])


def wrote(before, after):
    """Whether something wider than a blinking cursor changed."""
    changed = ImageChops.difference(before.convert("L"), after.convert("L")).point(lambda v: 255 if v > 40 else 0).getbbox()
    return bool(changed) and changed[2] - changed[0] > 5


def judged(friend, text, secret, spot, before):
    """Whether the text stands in the field, by the surest witness there is, and what was seen instead."""
    if secret:  # A password cannot be copied out, so its dots have to show.
        end = time.monotonic() + SEEN_WITHIN
        while not wrote(before, friend.picture().crop(box(spot))):
            if time.monotonic() > end:
                return False, "the field looks as before"
            time.sleep(0.2)
        return True, ""
    held = friend.copied()
    if tidy(held) == tidy(text):
        return True, ""
    if not held:
        friend.do_key("Control+ArrowLeft")  # The cursor beside the last letter spoils the reading.
        if eyes.alike(text, [w["name"] for w in friend.field_words([spot])]):
            return True, ""
    return False, f"the field copied out holds {held!r}"


def typed(friend, text, secret, delay, spot):
    """Types where the keys now go; tells whether it arrived in this field."""
    before = friend.picture().crop(box(spot))
    friend.do_type(text, max(delay, PACE))
    friend.do_key("ArrowRight")  # On a rented Mac the last key of a burst took effect only with a key after it.
    return judged(friend, text, secret, spot, before)


def clicked(friend, text, secret, delay, spot):
    friend.click(spot["x"] + spot["w"] / 2, spot["y"] + spot["h"] / 2)
    time.sleep(0.4)
    if not secret:
        friend.do_key("Control+a")
    elif held := friend.copied():  # Selects all too; only a field that shows its text gives any.
        return False, f"the cursor stayed in a field that holds {held!r}"
    return typed(friend, text, secret, delay, spot)


def walked(friend, text, secret, delay, spot):
    """Tab from field to field, as a person at the keyboard does; a field that holds something else is left alone."""
    for tabs in range(1, TABS + 1):
        friend.do_key("Tab")
        time.sleep(0.3)
        held = friend.copied(deselect=False)
        if held and (secret or not eyes.alike(text, [held], 0.5)):
            continue
        done, _ = typed(friend, text, secret, delay, spot)
        if done:
            return True, f"after {tabs} times Tab"
        friend.do_key("Control+a")
        friend.do_key("Backspace")
        friend.do_key("ArrowRight")
    return False, f"not reached with {TABS} times Tab"


def fill(friend, text, secret, delay, what):
    spot = friend.settled(**what)
    spaces = any(c.isspace() for c in text)  # A space would press the button that Tab stops at.
    ways = [("a click", clicked), ("a second click", clicked) if spaces else ("the Tab key", walked)]
    tried = []
    for way, act in ways:
        done, seen = act(friend, text, secret, delay, spot)
        if done:
            return {"by": way, "failed before": tried}
        tried.append(f"{way}: {seen}")
    if secret:  # What the person does next tells whether it took.
        return {"by": "unseen", "failed before": tried}
    raise NotSeen(f"{what} was not filled; {'; '.join(tried)}")
