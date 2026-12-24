# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Finding the voice channel row in the rail, and clicking it until the call opens."""
import time

import e2e_labels as L

CALL_CLICKS = 3
CALL_OPEN_SECONDS = 5
NEGOTIATING = "Negotiating audio"


def _click_channel_row(client, channel, timeout=90):
    """A plain `client.click(channel)` risks landing on the row's own
    kebab ('Manage <channel>') instead of the row, once the roster grows
    a participant count and the row's own text stops being an exact match
    ('lounge' becomes 'lounge\\n1') - `e2e_js.click`'s containment rule
    then prefers the kebab, since it sits nested inside the row's own
    tappable container, the same rule that correctly favours a reply's
    quote button over its enclosing row for a different search. Picking
    the row by its own name as a *prefix* sidesteps that rule entirely,
    without touching it and risking every other scenario that depends on
    it. A first join works with a plain click because the roster is still
    empty then, and this is that same click repeated once the roster is not.
    """
    client.tap(*channel_row_point(client, channel, timeout))
    client.settle(1.5)


def channel_row_point(client, channel, timeout=90):
    """Where the channel row's own text sits, found by prefix so the Manage kebab is never picked.

    Two reads in a row must agree: right after sign in the list above it is still filling, and a tap on the old spot hits nothing.
    """
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        at = next(((n["x"], n["y"]) for n in client.nodes()
                   if n["t"].lower().startswith(channel.lower())), None)
        if at is not None and at == last:
            return at
        last = at
        time.sleep(0.25)
    raise AssertionError(f"{client.name}: no row named {channel!r} held still")


def click_into_call(client, channel):
    """Clicks the voice channel row until the click lands, at most CALL_CLICKS times.

    Right after sign in the list can still move after the row held still, so a tap hits nothing.
    A new page address or new call text means it landed, and a landed click is never repeated:
    a second one can leave the call or open something else.
    """
    for _ in range(CALL_CLICKS):
        point = channel_row_point(client, channel)
        before = _call_signs(client)
        client.tap(*point)
        client.settle(1.5)
        if L.LEAVE_CALL in before:
            return
        deadline = time.time() + CALL_OPEN_SECONDS
        while True:
            if _call_signs(client) - before:
                return
            if time.time() >= deadline:
                break
            time.sleep(0.25)
    client.shot("call-never-opened")
    raise AssertionError(f"{client.name}: clicked {channel!r} {CALL_CLICKS} times and the call never opened "
                         f"(no {L.LEAVE_CALL!r}, no connecting screen, same page address)")


def _call_signs(client):
    """What the page shows of a call right now; anything new after a click means the click did something."""
    signs = {text for text in (L.LEAVE_CALL, NEGOTIATING) if client.find(text)}
    # The rail's own connection bar also reads "Connecting"; only the call's loader has a Cancel beside it.
    if client.find("Connecting") and client.find("Cancel", exact=True):
        signs.add("Connecting")
    signs.add(client.ev("location.href"))
    return signs
