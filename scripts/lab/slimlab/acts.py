# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What people do in slim-m, on every platform alike. Each act waits for what a person would wait for."""
import time

from .friend import FriendError

REACTIONS = ["Thumbs up", "Heart", "Laughing", "Celebrate", "Eyes"]


def open_app(friend):
    if friend.platform == "web":
        friend.ask("start", url=f"{friend.way.url}/app/")
    else:
        friend.ask("start")


def _account(friend, password):
    friend.fill(name="Username", role="field", text=friend.name)
    friend.fill(name="Password", role="field", text=password, secret=True)
    friend.tap(name="Create account", role="button")


def found_space(friend, password):
    """The first account of a new server, which owns it."""
    open_app(friend)
    if friend.platform != "web":
        friend.tap(name="Connect to a Space", timeout=40)
        friend.paste(name="chat.example", role="field", text=friend.way.url)
        friend.tap(name="Continue", role="button")
    _account(friend, password)
    # Only the founder is asked what the Space is for.
    friend.tap(name="Friends.", role="button", timeout=30)
    friend.tap(name="Continue", role="button")
    friend.find(name="general", role="button", timeout=30)


def invite(friend):
    friend.tap(name="Invite a friend", role="button")
    friend.tap(name="Copy link", role="button")
    end = time.time() + 10
    while "/invite/" not in (link := friend.ask("clipboard") or ""):
        if time.time() > end:
            raise FriendError(f"{friend.name}: tapped Copy link, but no link is on the clipboard: {link!r}")
        time.sleep(0.5)
    friend.tap(name="Close", role="button")
    return link


def join(friend, link, password):
    if friend.platform == "web":
        friend.ask("start", url=link)
        friend.tap(name="Open in browser")
        friend.ask("reader")
    else:
        open_app(friend)
        friend.tap(name="I have an invite", timeout=40)
        friend.paste(name="Invite code", role="field", text=link)
        friend.tap(name="Continue", role="button")
    _account(friend, password)
    friend.find(name="general", role="button", timeout=30)


def names(friend):
    return [i["name"] for i in friend.visible()]


def to_channels(friend):
    """On a phone the list of channels is a screen of its own."""
    if friend.phone and "Back to channels" in names(friend):
        friend.tap(name="Back to channels", role="button")
        friend.gone(name="Back to channels")


def to_call(friend, name="General"):
    """The screen of the call one is in, from wherever one is."""
    if friend.phone and not any(n.startswith(("Turn on camera", "Turn off camera")) for n in names(friend)):
        join_call(friend, name)


def camera(friend, on):
    to_call(friend)
    friend.tap(name="Turn on camera" if on else "Turn off camera", role="button")
    friend.find(name="Turn off camera" if on else "Turn on camera", role="button", timeout=20)


def recover(friend):
    """After a failed step: closes what lies open, so that the next steps are not spoiled."""
    if friend.phone:
        friend.ask("foreground")
    else:
        friend.key(key="Escape")


def open_channel(friend, name):
    to_channels(friend)
    friend.tap(name=name, role="button")
    friend.find(name=f"Message #{name}", role="field")


def write(friend, channel, text):
    friend.fill(name=f"Message #{channel}", role="field", text=text)
    send(friend)
    return time.time()


def send(friend):
    if friend.phone:
        friend.tap(name="Send message", role="button")
    else:
        friend.key(key="Enter")


def react(friend, text, reaction):
    friend.tap(name=text, button=3)
    try:
        friend.tap(name=reaction, role="button", by="tree", timeout=4)
    except FriendError:
        # Some apps keep this menu out of their screen reader tree, and a small picture has no words: count from the word below the row.
        friend.tap(name="Reply", exact=True, by="picture", beside=[-17 + 31 * REACTIONS.index(reaction), -38])


def send_picture(friend, channel, code, caption):
    """Draws a picture that only this friend has and sends it from the clipboard."""
    path = str(friend.recorder.private / f"picture-{code}.png")
    friend.ask("draw", path=path, code=code)
    friend.tap(name=f"Message #{channel}", role="field")
    time.sleep(0.4)
    friend.paste_file(path=path)
    friend.find(name="Remove attachment", timeout=15)
    friend.fill(name=f"Message #{channel}", role="field", text=caption)
    send(friend)


def join_call(friend, name="General"):
    to_channels(friend)
    friend.tap(name=name, role="button")
    friend.find(name="Leave call", role="button", timeout=30)


def leave_call(friend):
    friend.tap(name="Leave call", role="button")
    friend.gone(name="Leave call", role="button")
