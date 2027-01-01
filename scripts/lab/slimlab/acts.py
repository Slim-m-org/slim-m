# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What people do in slim-m, on every platform alike. Each act waits for what a person would wait for."""
import contextlib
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
    # Only the founder is asked where the group is now, where the server can copy one, and then what the Space is for.
    if friend.find_any(names=["Nowhere yet", "Friends."], timeout=30) == "Nowhere yet":
        friend.tap(name="Nowhere yet", role="button")
    friend.tap(name="Friends.", role="button", timeout=30)
    friend.tap(name="Continue", role="button")
    friend.find(name="general", role="button", timeout=30)


def invite(friend):
    # A narrow window has no list of members with its button, but the first page of a new Space offers the same.
    friend.tap(name=friend.find_any(names=["Invite a friend", "Invite friends"]), role="button")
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
        friend.tap(name="Open in web", role="link", exact=True)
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


def on_call_screen(friend):
    return any(n.startswith(("Turn on camera", "Turn off camera")) for n in names(friend))


def to_call(friend, name="General"):
    """The screen of the call one is in, from wherever one is."""
    if on_call_screen(friend):
        return
    if any(n.startswith("Back to the call") for n in names(friend)):
        friend.tap(name="Back to the call", role="button")
    else:
        join_call(friend, name)
    friend.find_any(names=["Turn on camera", "Turn off camera"])


def in_call(friend):
    """Whether the friend's screen says so, on the call's own screen or on another."""
    return any(n.startswith(("Leave call", "Back to the call")) for n in names(friend))


def camera(friend, on):
    to_call(friend)
    friend.tap(name="Turn on camera" if on else "Turn off camera", role="button")
    friend.find(name="Turn off camera" if on else "Turn on camera", role="button", timeout=20)


def recover(friend):
    """After a failed step: closes what lies open, so that the next steps are not spoiled."""
    if friend.phone:
        # A phone app has no one key that closes all; started anew it stands on a known screen.
        with contextlib.suppress(FriendError):  # It may not be running.
            friend.ask("stop")
        friend.ask("start", within=300)
        # Stopped in a call, the app asks whether to go back, over everything else; the next step joins by its own way.
        with contextlib.suppress(FriendError):
            friend.find(name="Rejoin the call?", timeout=45)
            friend.tap(name="Not now", role="button")
            friend.gone(name="Rejoin the call?")
    else:
        friend.key(key="Escape")


def open_channel(friend, name="general"):
    if any(n.startswith(f"Message #{name}") for n in names(friend)):
        return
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


def share_screen(friend, wanted=()):
    """Shares the first of `wanted` that the app offers, or else whatever stands first in its list. A browser asks nothing here. Tells what was on offer."""
    to_call(friend)
    before = set(names(friend))
    friend.tap(name="Share a screen", role="button")
    if friend.platform == "web":
        friend.find(name="Stop sharing", timeout=20)
        return []
    time.sleep(4)
    friend.look("share-choice")
    offered = [i["name"] for i in friend.visible() if i["role"] in ("button", "radio", "img") and i["name"] and i["name"] not in before and i["name"] not in ("Cancel", "Close", "Dismiss")]
    pick = next((o for w in wanted for o in offered if w in o), offered[0] if offered else None)
    if not pick:
        raise FriendError(f"{friend.name}: tapped Share a screen, but nothing is on offer")
    friend.tap(name=pick, exact=True)
    return offered


def stop_sharing(friend):
    to_call(friend)
    # The stage changes height as the shared picture gets its shape, and the button goes with it.
    friend.look("before-stop-sharing")
    if friend.platform == "macos":
        # The first click into a window behind another one only brings it forward, measured by mac_first_click.
        friend.ask("foreground")
    friend.tap(name="Stop sharing", role="button", still=1.5)
    try:
        friend.gone(name="Stop sharing")
    except FriendError as error:
        friend.look("stop-sharing-stayed")
        # A second tap tells a tap that missed from a button that does nothing; the step stays red either way.
        tapped = friend.tap(name="Stop sharing", role="button", still=1.5)
        try:
            friend.gone(name="Stop sharing")
        except FriendError:
            raise FriendError(f"{error}; a second tap at {tapped['x']:.0f},{tapped['y']:.0f} did not stop it either") from error
        raise FriendError(f"{error}; a second tap at {tapped['x']:.0f},{tapped['y']:.0f} stopped it") from error


def watch(friend, sharer):
    """A shared screen is shown only to those who ask for it, once in a call: who asked before is shown the same person's next one right away."""
    to_call(friend)
    button, end = f"Watch {sharer.name}'s screen", time.time() + 20
    while time.time() < end and not any(n.startswith(button) for n in names(friend)):
        if any(who == sharer.number for who, _ in friend.ask("codes", quiet=True)):
            return
        time.sleep(0.5)
    friend.tap(name=button, role="button")


def join_call(friend, name="General"):
    to_channels(friend)
    friend.tap(name=name, role="button")
    friend.find(name="Leave call", role="button", timeout=90)


def leave_call(friend):
    friend.tap(name="Leave call", role="button")
    friend.gone(name="Leave call", role="button")
