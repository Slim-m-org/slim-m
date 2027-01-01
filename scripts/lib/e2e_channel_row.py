# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""Finding the voice channel row in the rail, and pressing it once until the call opens.

The press is made inside the page, on the row as it is at that moment. A pointer tap at a
position read earlier can land on another row: after a reload the operator alert banner
arrives late and pushes the rail down, putting a direct message where the channel was.
"""
import json
import time

import e2e_labels as L

CALL_OPEN_SECONDS = 30
NEGOTIATING = "Negotiating audio"

# The button before its wrapper: with people listed under it, a node around row and roster has the name and ignores a click.
PRESS_ROW_JS = """
(function(want){
  var rows = Array.prototype.filter.call(document.querySelectorAll('flt-semantics'), function(e){
    var tappable = e.hasAttribute('flt-tappable') || e.getAttribute('role') === 'button';
    var name = (e.getAttribute('aria-label') || e.textContent || '').trim().toLowerCase();
    return tappable && name.indexOf(want) === 0 && e.getBoundingClientRect().width > 0;
  });
  function wrapper(e){ return e.getAttribute('role') === 'button' ? 0 : 1; }
  rows.sort(function(a, b){ return wrapper(a) - wrapper(b) || a.getBoundingClientRect().left - b.getBoundingClientRect().left; });
  if (!rows.length) return false;
  rows[0].click();
  return true;
})(%s)"""


def press_channel_row(client, channel, timeout=90):
    """Presses the channel's row once, waiting only for there to be one."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        if client.ev(PRESS_ROW_JS % json.dumps(channel.lower())):
            return
        time.sleep(0.25)
    raise AssertionError(f"{client.name}: no row named {channel!r} to press")


def _click_channel_row(client, channel, timeout=90):
    """A plain `client.click(channel)` risks the row's own kebab ('Manage <channel>') once the
    roster grows a participant count and the row's text stops being an exact match."""
    press_channel_row(client, channel, timeout)
    client.settle(1.5)


def channel_row_point(client, channel, timeout=90):
    """Where the channel row's own text sits, found by prefix so the Manage kebab is never picked.

    For aiming a pointer (a hover, a right click); to press the row use [press_channel_row].
    Two reads in a row must agree: right after sign in the list above it is still filling.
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
    """Presses the voice channel row and waits for the call to show.

    Pressed exactly once: a press that may have worked is never repeated, since a second
    one can leave the call or open something else.
    """
    before = _call_signs(client)
    press_channel_row(client, channel)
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
    raise AssertionError(f"{client.name}: pressed {channel!r} and no call showed in {CALL_OPEN_SECONDS}s "
                         f"(no {L.LEAVE_CALL!r}, no connecting screen); the page is at {client.ev('location.href')}")


def _call_signs(client):
    """What the page shows of a call right now. A new page address alone is not one: any row changes that."""
    signs = {text for text in (L.LEAVE_CALL, NEGOTIATING) if client.find(text)}
    # The rail's own connection bar also reads "Connecting"; only the call's loader has a Cancel beside it.
    if client.find("Connecting") and client.find("Cancel", exact=True):
        signs.add("Connecting")
    return signs
