#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""A made-up person uses the real slim-m app in the iPhone simulator through its screen, together with a friend in a browser, on a throwaway Space.

    iphone_story.py BUILT PHONE OUT [--rounds 3] [--steps 1-6,9] [--seed 1]
    iphone_story.py check BUILT  whether every part is there
    iphone_story.py table OUT    the table of a story that was cut off
BUILT holds slimm-server, livekit, web/ and Runner.app; PHONE is the folder of friend/iphone/ready.py, which made the phone ready.
"""
import argparse
import json
import os
import random
import shutil
import signal
import subprocess
import sys
import time
import traceback
from pathlib import Path

from PIL import Image, ImageChops

from slimlab import acts, media
from slimlab.friend import HELPERS, Friend, FriendError
from slimlab.native import Space
from slimlab.recorder import Recorder
from slimlab.steps import Steps
from slimlab.story import TABLE, Story, summary, untried_first

ORDER = (1, 2, 3, 4, 5, 6, 9, 11, 12, 13, 14, 7, 10, 8)  # The most telling first, for the hour may end.
NOT_HERE = {}  # Step and reason, once a run has shown that the simulator cannot do it.
LETTERS = ("extra-small", "accessibility-large", "large")


def numbers(text):
    """1-6,9 as numbers."""
    parts = [part.split("-") for part in text.split(",")]
    return {n for part in parts for n in range(int(part[0]), int(part[-1]) + 1)}


# What a person does differently on an iPhone.
def beside(friend):
    """A tap beside a sheet or a menu closes it."""
    friend.ask("tap_at", x=60, y=60)
    time.sleep(1)


def account(friend, password, founder=False):
    friend.fill(name="Username", role="field", text=friend.name, timeout=40)
    friend.fill(name="Password", role="field", text=password, secret=True)
    friend.ask("reveal", within=240, name="Create account", role="button")  # The keyboard leaves it below the edge of the page.
    friend.tap(name="Create account", role="button")
    # The first person of a Space is asked where the group is now, where the server can copy one, and what the Space is for. The pages slide over the channels.
    if founder:
        if friend.find_any(names=["Do this later", "What is this Space for?"], timeout=90) == "Do this later":
            # The page had only just come up when a tap on it was lost, so this waits as a reader would, and says so if the page stays.
            friend.tap(name="Do this later", role="button", still=1.5)
            friend.gone(name="Do this later", role="button", timeout=30)
        friend.tap(name="Skip", role="button", timeout=90)
        friend.gone(name="Skip", role="button", timeout=30)
    friend.find(name="general", role="button", timeout=90)


def found_space(friend, password):
    friend.ask("start", within=300)
    friend.tap(name="Connect to a Space", timeout=60)
    field = friend.find_any(names=["Server address", "chat.example"], timeout=20)
    friend.paste(name=field, role="field", text=friend.way.url)
    friend.tap(name="Continue", role="button")
    account(friend, password, founder=True)


def invite(friend):
    """On a phone the way to an invite is the list of members, which slides in from the right, and a tap beside a sheet or list closes it."""
    if friend.phone:
        acts.open_channel(friend, "general")
        friend.tap(name="Show members", role="button")
    friend.tap(name="Invite a friend", role="button")
    friend.find(name="Works for", timeout=20)  # Until the link is made the buttons are grey.
    friend.tap(name="Copy link", role="button")
    end = time.time() + 15
    while "/invite/" not in (link := friend.ask("clipboard") or ""):
        if time.time() > end:
            raise FriendError(f"{friend.name}: tapped Copy link, but no link is on the clipboard: {link!r}")
        time.sleep(0.5)
    friend.look("invite")
    if not friend.phone:
        friend.tap(name="Close", role="button")
        return link
    for name in ("Who can use it", "Invite a friend"):
        beside(friend)
        friend.gone(name=name)
    return link


def join(friend, link, password, by):
    """The invite link is pasted into the app, or tapped somewhere else, which opens the app."""
    friend.ask("start", within=300)
    friend.find(name="I have an invite", timeout=60)
    if by == "paste":
        friend.tap(name="I have an invite")
        friend.paste(name="Invite code", role="field", text=link)
        friend.tap(name="Continue", role="button")
    else:
        friend.ask("open", url=f"slimm://join?server={friend.way.url}&code={link.rstrip('/').rsplit('/', 1)[1]}")
    account(friend, password)


def send_photo(friend, channel, code, caption):
    """From the phone's photos, through the strip above the keyboard."""
    path = str(friend.recorder.private / f"picture-{code}.png")
    friend.ask("draw", path=path, code=code)
    friend.paste_file(path=path)
    friend.tap(name="More actions", role="button")
    friend.tap(name="Photo library", role="button")
    friend.tap(name="Attach photo", timeout=30)  # The newest comes first.
    friend.find(name="Remove attachment", timeout=30)
    # A tap on the field gives the strip's place back to the keyboard.
    friend.fill(name=f"Message #{channel}", role="field", text=caption)
    friend.tap(name="Send message", role="button")


def menu_of(friend, text):
    """Holds the finger on a message until its menu opens. Tells how many times that took, for once should be enough."""
    for presses in (1, 2):
        friend.tap(name=text, button=3)
        try:
            friend.find(name="Reply", role="button", by="tree", timeout=5)
            return presses
        except FriendError:
            if presses == 2:
                raise


def movement(looks):
    """moving, frozen or flat, from small grey pictures of one tile, and how much of it changed from look to look."""
    changed = [round(sum(difference > 25 for difference in ImageChops.difference(old, new).tobytes()) / (old.width * old.height), 3) for old, new in zip(looks, looks[1:])]
    if any(high - low < 20 for low, high in (look.getextrema() for look in looks)):
        return "flat", changed
    # A face that lights up while somebody speaks changes far less than this.
    return "moving" if sum(share > 0.02 for share in changed) > len(changed) * 0.7 else "frozen", changed


CALL_BUTTONS = ("Mute", "Deafen", "Turn on camera", "Share a screen", "More", "Leave call")
TOUCH = 24  # No finger and no screen reader finds anything smaller: every button of a call is drawn twice this size.


def too_small(items):
    """Buttons of the call that a screen reader is told are too small to be the drawn button, with where it is told they are."""
    return {i["name"].split("\n")[0]: [round(i[k]) for k in "xywh"] for i in items
            if i["role"] == "button" and i["name"].split("\n")[0] in CALL_BUTTONS and min(i["w"], i["h"]) < TOUCH}


class PhoneSteps(Steps):
    arrive_s, reaction_s = 60, 45  # A rented Mac with a simulator and a browser; the answer tells how long it really took.

    def pictures(self):
        """The page of the call with everybody's picture. A failed step leaves the app started anew and out of the call."""
        self.on_call()
        acts.to_call(self.app)
        self.leave_chat()
        self.app.find(name="Leave call", role="button")

    def leave_chat(self):
        """The call's chat takes the place of the call's page and of the way back to the channels."""
        if "Back to call" in acts.names(self.app):
            self.app.tap(name="Back to call", role="button")

    def chat(self):
        """In a call people write in the call's own chat, which is another room than the text channel. On a phone it takes the place of the pictures."""
        for friend in self.both:
            if not any(name.startswith("Message #General") for name in acts.names(friend)):
                self.pictures() if friend is self.app else acts.to_call(friend)
                friend.tap(name="Toggle text chat")
                friend.find(name="Message #General", role="field")

    def in_channel(self):
        if any(acts.in_call(friend) for friend in self.both):
            self.chat()
        else:
            super().in_channel()

    def reaction(self):
        """Each gives one to a message of the other, whose screen then shows one more than before."""
        shown = lambda friend: sum("reaction, " in name for name in acts.names(friend))
        told = {}
        for writer, reader in (self.both, reversed(self.both)):
            text, reaction = self.line(), self.pick.choice(acts.REACTIONS)
            acts.write(writer, "general", text)
            reader.find(name=text, timeout=self.arrive_s)
            before, given = shown(writer), time.time()
            if reader is self.app:
                told["long presses until the menu came"] = menu_of(reader, text)
                reader.tap(name=reaction, role="button", by="tree")
            else:
                acts.react(reader, text, reaction)
            while shown(writer) <= before:
                if time.time() - given > self.reaction_s:
                    raise FriendError(f"{reader.name} gave {reaction}, but {writer.name} is not shown it")
                time.sleep(0.2)
            told[f"{reader.name} gives {reaction}"] = {"seen after s": round(time.time() - given, 1)}
        return told

    def picture(self):
        """Each sends a picture with a pattern of its own, and the other's screen shows that very pattern."""
        told = {}
        for sender, reader in (self.both, reversed(self.both)):
            code, caption = self.pick.randrange(1, 16384), self.line()
            (send_photo if sender is self.app else acts.send_picture)(sender, "general", code, caption)
            sent = time.time()
            reader.find(name=caption, timeout=self.arrive_s)
            while [3, code] not in (seen := reader.ask("codes")):
                if time.time() - sent > 90:
                    raise FriendError(f"{reader.name} got the words but the picture {code} is not on the screen, only {seen}")
                time.sleep(0.5)
            told[f"{sender.name} to {reader.name}"] = {"read back after s": round(time.time() - sent, 1)}
        return told

    def reader(self):
        """What VoiceOver is told: every button of the call has a name, the ones people need are there, and so is the menu of a message."""
        self.pictures()
        buttons = [i for i in self.app.tree("reader")["items"] if i["role"] == "button" and i["w"] > 0 and i["h"] > 0]
        nameless = [[round(i[k]) for k in "xywh"] for i in buttons if not i["name"].strip()]
        names = [i["name"].split("\n")[0] for i in buttons]
        missing = [name for name in ("Leave call", "Turn on camera", "Share a screen", "Mute") if name not in names]
        self.chat()
        text, before = self.line(), acts.names(self.app)
        acts.write(self.app, "general", text)
        presses = menu_of(self.app, text)
        time.sleep(1)
        menu = [name for name in acts.names(self.app) if name not in before and text not in name]
        self.app.tree("message-menu")
        self.app.look("message-menu")
        beside(self.app)
        small = too_small(buttons)
        return {"ok": not nameless and not missing and not small and any("Reply" in name for name in menu), "buttons": len(buttons), "nameless": nameless, "missing": missing,
                "told as too small to be where they are drawn": small, "message menu": menu[:14], "long presses": presses}

    def seen(self, sender, seconds=6):
        """The simulator's made-up camera draws a moving bar and no clock, so the browser's picture of it is told by its movement."""
        if sender is not self.app:
            return super().seen(sender, seconds)
        acts.to_call(self.web)
        tile = max((i for i in self.web.visible() if i["name"].startswith(f"{sender.name},")), key=lambda i: i["w"] * i["h"])
        looks, path = [], str(self.web.recorder.private / "look.png")
        for _ in range(seconds * 2):
            self.web.ask("shot", path=path, quiet=True)
            looks.append(Image.open(path).convert("L").crop((tile["x"], tile["y"], tile["x"] + tile["w"], tile["y"] + tile["h"])).resize((64, 36)))
            time.sleep(0.5)
        picture, changed = movement(looks)
        return {"ok": picture == "moving", "picture": picture, "changed share": changed}

    def camera(self):
        self.pictures()
        return super().camera()

    def screen(self):
        """The browser shows its screen and the phone watches. The other way is tried too and only told: sending needs iOS to record the screen for an app."""
        self.pictures()
        self.web.tap(name="Share a screen", role="button")
        try:
            self.app.tap(name=f"Watch {self.web.name}'s screen", timeout=20)
            time.sleep(4)
            told = self.seen(self.web)
            self.app.look("watching")
        finally:
            with_care(self.web.tap, name="Stop sharing", role="button")
        time.sleep(2)
        if small := too_small(self.app.visible()):
            # Tapping the place a screen reader is told of would hit something else, so the phone's own share is not tried.
            return {**told, "ok": False, "told as too small to be where they are drawn": small}
        self.app.tap(name="Share a screen", role="button")
        time.sleep(8)
        self.app.look("asked-to-share")
        said = [name for name in acts.names(self.app) if "shar" in name.lower() or "broadcast" in name.lower()]
        return {**told, "the phone after asking to share": said[:4], "windows of iOS": [a["window"] for a in self.app.ask("answered")][-2:]}

    def locked(self):
        """In the pocket: the screen is off and the call goes on."""
        self.on_call()
        self.app.ask("lock")
        try:
            heard = self.talk("locked", 2)
            stays = self.app.ask("locked")
        finally:
            self.app.ask("unlock")
            self.app.ask("foreground")
        self.app.find(name="Leave call", role="button", timeout=20)
        return {**heard, "ok": heard["ok"] and stays, "the screen was locked meanwhile": stays}

    def looks(self):
        """Other letter sizes, dark, and the phone on its side, in the call: its buttons stay, and nothing with a name leaves the screen."""
        self.pictures()
        told, good = {}, True
        try:
            for title, what, how in [(size, "look_like", {"letters": size}) for size in LETTERS] + [(a, "look_like", {"appearance": a}) for a in ("dark", "light")] + [("on its side", "turn", {}), ("upright", "turn", {})]:
                self.app.ask(what, **how)
                time.sleep(3)
                self.app.look(title.replace(" ", "-"))
                items, screen = self.app.visible(), self.app.ask("view", quiet=True)["screen"]
                outside = [i["name"][:40] for i in items if i["role"] == "button" and (i["x"] + i["w"] > screen["width"] + 2 or i["y"] + i["h"] > screen["height"] + 2 or min(i["x"], i["y"]) < -2)]
                stays = any(i["name"] == "Leave call" for i in items)
                told[title] = {"things": len(items), "buttons outside": outside[:5], "Leave call": stays}
                good = good and stays and not outside
        except FriendError:
            with_care(self.app.ask, "look_like", letters="large", appearance="light")
            if self.app.ask("view", quiet=True)["screen"]["width"] > self.app.ask("view", quiet=True)["screen"]["height"]:
                with_care(self.app.ask, "turn")
            raise
        return {"ok": good, **told}


def with_care(act, *given, **more):
    try:
        return act(*given, **more)
    except FriendError as error:
        print("    ", str(error)[:300], flush=True)


def driver_lives(given):
    """The driver may die, which is no fault of the app; it is then started again before the next step."""
    subprocess.run([sys.executable, "-u", str(HELPERS / "iphone/ready.py"), "driver", str(given.phone)], check=True, timeout=1300)


def servers_said(space, to, name):
    for log in (space.folder / "servers").glob("*.log"):
        shutil.copy(log, to / f"{name}-{log.name}")


def first_space(story, recorder, given, env):
    """Step 1: the phone founds a Space of its own and makes an invite, and the invite lets the browser in."""
    with Space(given.built, recorder.private / "first", "First") as space:
        app, web = Friend("ann", "iphone", recorder, space.way(), 1, env("ann")), Friend("ben", "web", recorder, space.way(), 2)
        try:
            app.ask("fresh", within=400, app=str(given.built / "Runner.app"))
            found_space(app, "lab-pass-ann-1")
            link = invite(app)
            acts.join(web, space.link(link, web.way), "lab-pass-ben-1")
            text = f"hello {random.Random(story.seed).randrange(10**6)}"
            acts.open_channel(app, "general")
            acts.open_channel(web, "general")
            acts.write(web, "general", text)
            app.find(name=text, timeout=15)
            return {"invite": "/invite/" in link, "the invited friend's words arrive": True}
        except FriendError:
            with_care(app.tree, "first-space")
            raise
        finally:
            for friend in (app, web):
                with_care(friend.look, "first-space")
                with_care(friend.end)
            servers_said(space, recorder.folder, "first")


class CutOff(BaseException):
    """The time is up, or the runner wants to stop. No Exception, so that no step takes it for a failure of its own."""


def cut_off(*_):
    for name in (signal.SIGINT, signal.SIGTERM):
        signal.signal(name, signal.SIG_IGN)  # Once is enough: the tidying is not to be cut off as well.
    signal.signal(signal.SIGALRM, signal.SIG_DFL)  # Tidying that hangs is ended for good.
    signal.alarm(150)
    raise CutOff


def keep(given):
    """After every step, for a story may be cut off at any time."""
    (given.out / "rounds.json").write_text(json.dumps(given.told, indent=1, ensure_ascii=False))


def broke_off(given):
    """Told with the first step that had no turn yet."""
    done = {step["number"] for step in given.told[-1]}
    number = next((n for n in ORDER if n in {*given.steps, 2} and n not in done), 2)
    given.told[-1].append({"number": number, "step": TABLE[number], "ok": False, "told": "LAB the round broke off: " + traceback.format_exc().strip()[-300:]})


def play(number, given):
    seed, wanted = given.seed + number - 1, given.steps
    recorder = Recorder(given.out / f"round-{number}", given.out / "private" / f"round-{number}", seed=seed, platform="iphone simulator")
    # Made during a call, they keep the Mac so busy that the call itself falls seconds behind.
    media.sentences(recorder, 6)
    story = Story(recorder, seed)
    given.told.append(story.steps)
    env = lambda name: {"FILES": str(recorder.folder / name)}
    print(f"== round {number}, seed {seed}", flush=True)
    until = time.time() + given.minutes * 60 / given.rounds
    try:
        driver_lives(given)
        if 1 in wanted:
            story.step(1, lambda: first_space(story, recorder, given, env))
            keep(given)
            if not story.steps[-1]["ok"]:
                driver_lives(given)
        space = Space(given.built, recorder.private / "second").up()
        story.after(space.down)
        story.after(lambda: servers_said(space, recorder.folder, "second"))
        app, web = Friend("cas", "iphone", recorder, space.way(), 1, env("cas")), Friend("dee", "web", recorder, space.way(), 2)
        story.friends += [app, web]
        for friend in story.friends:
            story.after(friend.end)
        steps = PhoneSteps(story, app, web)
        by = ("paste", "tap")[(number - 1) % 2]

        def come_together():
            acts.found_space(web, "lab-pass-dee-1")
            app.ask("fresh", within=400, app=str(given.built / "Runner.app"))
            join(app, space.link(invite(web), app.way), "lab-pass-cas-1", by)
            for friend in (web, app):
                acts.open_channel(friend, "general")
            return {"link": by, "windows of iOS": app.ask("answered")}

        came = story.step(2, come_together)
        keep(given)
        if not came:
            return
        first = [(3, steps.messages), (4, steps.reaction), (5, steps.picture), (6, steps.call)]
        rest = [(9, lambda: steps.cut(("link", "silent")[number % 2])), (11, steps.away), (11, steps.locked), (0, lambda: steps.clips("lab-pass-dee-1")), (12, steps.looks),
                (13, steps.reader), (14, steps.cost), (7, steps.camera), (10, steps.bad_line), (8, steps.screen)]
        for step, act in first + untried_first(rest, given.told[:-1]):
            if (step or 6) in wanted and (0 < step <= 6 or time.time() < until):
                if not story.steps[-1]["ok"]:
                    driver_lives(given)
                story.step(step, act, "phone locked while the call goes on" if act == steps.locked else "soundboard clips in a call" if not step else None)
                keep(given)
    finally:
        recorder.close(steps=story.steps)
        story.close()


def missing(built):
    """The parts without which no story can be told."""
    return [part for part in ("web/index.html", "slimm-server", "livekit", "Runner.app/Info.plist") if not (built / part).is_file()]


def main():
    if sys.argv[1:2] == ["check"]:
        if gone := missing(Path(sys.argv[2])):
            print(f"::error::the story cannot begin without {', '.join(gone)}")
        return int(bool(gone))
    if sys.argv[1:2] == ["table"]:
        summary(json.loads((Path(sys.argv[2]) / "rounds.json").read_text()), NOT_HERE, "the iPhone simulator, cut off")
        return 1
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("built", type=lambda p: Path(p).resolve())
    parser.add_argument("phone", type=lambda p: Path(p).resolve())
    parser.add_argument("out", type=lambda p: Path(p).resolve())
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--steps", type=numbers, default=set(TABLE))
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--minutes", type=float, default=600, help="for all rounds; steps after 6 are left out when a round has used up its share, and 3 minutes later all ends")
    given = parser.parse_args()
    given.until = time.time() + given.minutes * 60
    os.environ["IPHONE"] = (given.phone / "iphone").read_text().strip()
    begin, given.told, whole = time.time(), [], False
    given.out.mkdir(parents=True, exist_ok=True)
    keep(given)
    for name in (signal.SIGINT, signal.SIGTERM, signal.SIGALRM):
        signal.signal(name, cut_off)
    signal.alarm(max(1, int(given.minutes * 60) + 180))
    try:
        for number in range(1, given.rounds + 1):
            if time.time() < given.until:
                try:
                    play(number, given)
                except Exception:  # A round that breaks off must not take the others and the table with it.
                    traceback.print_exc()
                    broke_off(given)
                keep(given)
        whole = bool(given.told)
    except CutOff:
        print("CUT OFF: what was not finished counts as not tried", flush=True)
    summary(given.told, NOT_HERE, "the iPhone simulator")
    (given.out / "told").touch()
    print(f"{time.time() - begin:.0f} s")
    return int(not whole or any(not s["ok"] for steps in given.told for s in steps))


if __name__ == "__main__":
    sys.exit(main())
