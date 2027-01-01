# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The steps of the table for two friends in one Space: `app`, the platform under test, and `web`, the friend in a browser. Each looks at both sides."""
import json
import time
import urllib.parse
import urllib.request

from . import acts, media
from .friend import HELPERS, FriendError

WORDS = "apple boat cloud drum eagle fern grape house igloo jacket kite lemon moon nest olive piano queen robin sail tulip".split()
GONE_S = 20


class Steps:
    arrive_s, reaction_s = 15, 12  # How long a message or a reaction may take to show.

    def __init__(self, story, app, web):
        self.story, self.app, self.web, self.both = story, app, web, [app, web]
        self.pick = story.pick

    def line(self):
        return " ".join(self.pick.choices(WORDS, k=self.pick.randint(2, 6))) + f" {self.pick.randrange(1000)}"

    def seed(self):
        return self.pick.randrange(10**6)

    # Messages.
    def told_apart(self, writer, reader, text, timeout):
        """One message, with the seconds until the server got it and until the reader's screen was found to show it, which on a busy machine is later."""
        posted = len(writer.way.posted)
        writer.fill(name="Message #general", role="field", text=text)
        pressed = time.time()
        acts.send(writer)
        sent = time.time()
        found = reader.find(name=text, timeout=timeout) or {}
        seen = time.time()
        told = {"arrived_after_s": round(seen - sent, 2)}
        if after := writer.way.posted[posted:]:
            told.update({"server got it after s": round(after[0] - pressed, 2), "seen after the server got it s": round(seen - after[0], 2)})
        if looking := {key: found[key] for key in ("looks", "longest_look_s", "picture_reads_s") if key in found}:
            told["the looking"] = looking
        return told

    def in_channel(self):
        for friend in self.both:
            acts.open_channel(friend)

    def messages(self, count=2):
        """Each writes in turn, and the other sees it."""
        self.in_channel()
        took = {f.name: [] for f in self.both}
        apart = {f.name: [] for f in self.both}
        for n in range(count * 2):
            writer, reader = self.both[n % 2], self.both[1 - n % 2]
            told = self.told_apart(writer, reader, self.line(), self.arrive_s)
            took[writer.name].append(told.pop("arrived_after_s"))
            apart[writer.name].append(told)
        return {"arrived_after_s": took, "sent and seen": apart}

    def reaction(self):
        """Each gives one to a message of the other, whose screen then shows one more than before."""
        shown = lambda friend: sum("reaction, " in name for name in acts.names(friend))
        self.in_channel()
        told = {}
        for writer, reader in (self.both, reversed(self.both)):
            text, reaction = self.line(), self.pick.choice(acts.REACTIONS)
            acts.write(writer, "general", text)
            reader.find(name=text, timeout=self.arrive_s)
            before, given = shown(writer), time.time()
            acts.react(reader, text, reaction)
            while shown(writer) <= before:
                if time.time() - given > self.reaction_s:
                    raise FriendError(f"{reader.name} gave {reaction}, but {writer.name} is not shown it")
                time.sleep(0.2)
            told[f"{reader.name} gives {reaction}"] = {"seen after s": round(time.time() - given, 1)}
        return told

    def picture(self):
        """Each sends a picture with a pattern of its own, and the other's screen shows that very pattern."""
        self.in_channel()
        told = {}
        for sender, reader in (self.both, reversed(self.both)):
            code, caption = self.pick.randrange(1, 16384), self.line()
            acts.send_picture(sender, "general", code, caption)
            sent = time.time()
            reader.find(name=caption, timeout=30)
            while [3, code] not in (seen := reader.ask("codes")):
                if time.time() - sent > 45:
                    raise FriendError(f"{reader.name} got the words but the picture {code} is not on the screen, only {seen}")
                time.sleep(0.5)
            told[f"{sender.name} to {reader.name}"] = {"read back after s": round(time.time() - sent, 1)}
        return told

    def server(self, path, data=None, kind="application/json", token=None):
        """One question to the server itself, for what no friend has to click."""
        head = {"Content-Type": kind, **({"Authorization": f"Bearer {token}"} if token else {})}
        with urllib.request.urlopen(urllib.request.Request(self.web.way.url + path, data, head), timeout=20) as answer:
            told = answer.read()
        return json.loads(told) if told else None

    # Calls.
    def talk(self, part, count=2, cut=None, back=None):
        """Both speak in turns; what the one said is looked for in what the other heard."""
        sentences = media.sentences(self.story.recorder, count * 2)
        for name in (part, f"{part}-again"):
            for friend in self.both:
                friend.ask("record", folder=str(friend.files / "sound" / name))
            # What a browser's buffer held while it listened says on which side a delay sits.
            web = [f for f in self.both if getattr(f, "platform", None) == "web"]
            before = {f.name: f.ask("stats", quiet=True) for f in web}
            time.sleep(1.5)
            for n, sentence in enumerate(sentences):
                media.speak(self.both[n % 2], sentence)
                time.sleep(6)
            time.sleep(1.5)
            buffered = {f.name: media.held(before[f.name], f.ask("stats", quiet=True)) for f in web}
            for friend in self.both:
                friend.ask("record_stop")
            ask = {f.name: f for f in self.both}
            told = media.report(self.story.recorder, list(ask), name, cut, handed=lambda name: ask[name].ask("handed"), back=back)
            if any(buffered.values()):
                told["a browser's buffer held ms"] = buffered
            if media.UNSAID not in told.values():
                break
        return told if name == part else {**told, "said twice": "the first time a speaker's own recording held nothing"}

    def leave_chat(self):
        """Where a call's chat hides the call's own buttons, goes back to where they are."""

    def app_in_call(self):
        self.leave_chat()
        return acts.in_call(self.app)

    def on_call(self):
        """Steps during a call can be played alone, too."""
        self.leave_chat()
        for friend in self.both:
            if not acts.in_call(friend):
                acts.join_call(friend)

    def call(self):
        for friend in self.both:
            acts.join_call(friend)
        time.sleep(3)
        return self.talk("call")

    def clips(self, password):
        """The other friend plays soundboard clips, and the app's loudspeaker is listened to. The server takes no Ogg from people, only the copy from Discord
        brings it, so the relay hands the app an Ogg file where the server has the plain one."""
        self.on_call()
        sign_in = json.dumps({"username": self.web.name, "password": password, "device_name": "lab"}).encode()
        token = self.server("/auth/login", sign_in)["access_token"]
        call = next(c["id"] for c in self.server("/channels", token=token) if c["name"] == "General")
        plain, told, good = (HELPERS / "sounds/plain.wav").read_bytes(), {}, True
        for title, (file, kind) in media.CLIPS.items():
            clip = self.server(f"/soundboard?name={urllib.parse.quote(title)}", plain, "audio/wav", token)["id"]
            self.app.way.instead[f"/soundboard/{clip}/audio"] = (kind, (HELPERS / "sounds" / file).read_bytes())
            folder = self.app.files / "sound" / f"clip-{title.replace(' ', '-')}"
            self.app.ask("record", folder=str(folder))
            time.sleep(1)
            played = time.time()
            self.server(f"/channels/{call}/voice/soundboard/{clip}/play", b"", token=token)
            time.sleep(6)
            self.app.ask("record_stop")
            found = media.clip_heard(folder)
            asked = self.app.way.served.get(f"/soundboard/{clip}/audio")
            told[title] = {"sounds": found > 0.6, "likeness": found, "the app fetched it after s": round(asked - played, 2) if asked else "never"}
            good = good and found > 0.6
        if not good:
            told["the app said"] = media.clip_trouble(self.app.ask("log"))
        return {"ok": good, **told}

    def seen(self, sender, seconds=6):
        """How the sender's moving picture looks to the other."""
        other = self.both[1 - self.both.index(sender)]
        acts.to_call(other)
        told = media.judge(other.ask("watch", who=sender.number, seconds=seconds))
        return {**told, "ok": told["picture"] == "moving"}

    def camera(self):
        told = {}
        for sender in self.both:
            acts.camera(sender, True)
            time.sleep(4)
            told[f"{sender.name} is seen"] = self.seen(sender)
            acts.camera(sender, False)
        return {"ok": all(t.pop("ok") for t in told.values()), **told}

    def share(self, sender, wanted=()):
        """What the sender's screen shows moves on the other's screen too, and goes when the sender stops."""
        other = self.both[1 - self.both.index(sender)]
        offered = acts.share_screen(sender, wanted)
        try:
            acts.watch(other, sender)
            time.sleep(4)
            told = self.seen(sender)
            other.look(f"{sender.name}-shares")
        finally:
            acts.stop_sharing(sender)
        other.gone(name=f"Watch {sender.name}'s screen")
        return {**told, **({"offered": [o[:40] for o in offered[:8]]} if offered else {})}

    def screen(self):
        """Each shares the whole screen. On the app's one stands a window with the lab's pattern."""
        if self.app.platform != "web":
            self.app.ask("show_pattern")
        told = {f"{sender.name} shares": self.share(sender, ("Screen", "screen", "Display")) for sender in self.both}
        return {"ok": all(t.pop("ok") for t in told.values()), **told}

    def one_window(self):
        self.app.ask("show_pattern")
        return self.share(self.app, ("Lab pattern",))

    def cut(self, how):
        """The app's way to the Space is gone for a while. Nobody touches the app; then all has to be as before."""
        self.on_call()
        self.in_channel()
        text, own = self.line(), self.line()
        self.app.network("cut", how=how)
        try:
            gone = time.time()
            acts.write(self.web, "general", text)
            time.sleep(max(0, GONE_S / 2 - (time.time() - gone)))
            self.app.look("while-cut")
            shown = acts.names(self.app)
            if any(text in n for n in shown):
                raise RuntimeError("the way was to be cut, but a message came through")
            during = [n for n in shown if any(word in n.lower() for word in ("connect", "offline", "waiting", "trying"))][:5]
            time.sleep(max(0, GONE_S - (time.time() - gone)))
        finally:
            self.app.network("back")
        back = time.time()
        self.app.find(name=text, timeout=60)
        caught_up = round(time.time() - back, 1)
        own_told = self.told_apart(self.app, self.web, own, max(20, self.arrive_s))
        in_call = [self.app_in_call(), acts.in_call(self.web)]
        # Each one's last sentence begins some 14 s into the talk, and has to fall where the delay is judged.
        time.sleep(max(0, back + media.SETTLE_S - 12 - time.time()))
        heard = self.talk("after-the-cut", 2, back=back)
        return {"ok": heard.pop("ok") and all(in_call), "how": how, "app said": during, "caught up after s": caught_up, "own message": own_told, "still in the call": in_call, **heard}

    def bad_line(self):
        """Each kind of bad line for one sentence each way and one message. With 20 % lost only the message and the call itself must survive."""
        self.on_call()
        told, good = {}, True
        for title, how in (("5 % lost", {"loss": 5}), ("20 % lost", {"loss": 20}), ("300 kbit", {"kbit": 300}), ("300 ms, unsteady", {"delay_ms": 300, "jitter_ms": 60})):
            # Looking whether the call is still on closes a phone's call chat, where the message has to be read.
            self.in_channel()
            self.app.network("slow", **how)
            before = dict(self.app.way.line.passed)
            try:
                heard = self.talk("bad-" + "".join(c for c in title if c.isalnum()), 1)
                text = self.line()
                sent = acts.write(self.web, "general", text)
                self.app.find(name=text, timeout=30)
                in_call = self.app_in_call()
                moved = {key: now - before[key] for key, now in self.app.way.line.passed.items()}
                if how.get("loss") and not moved["lost"]:
                    raise RuntimeError(f"the relay was to lose packets but lost none: {moved}")
                good = good and in_call and (heard["ok"] or how.get("loss") == 20)
                told[title] = {"heard": {k: v for k, v in heard.items() if k != "ok"}, "message after s": round(time.time() - sent, 1), "in the call": in_call,
                               "on the way": {"kB": (moved["up"] + moved["down"]) // 1000, "packets lost": moved["lost"]}}
            except FriendError as error:
                good, told[title] = False, str(error)
            finally:
                self.app.network("back")
        return {"ok": good, **told}

    def away(self):
        """The app is put away in the middle of the call, everybody talks on, and it comes back."""
        self.on_call()
        self.app.ask("background")
        time.sleep(2)
        # The system may tell the app's new state seconds late.
        end = time.time() + 10
        while (shown := self.app.ask("shown")) and time.time() < end:
            time.sleep(1)
        try:
            heard = self.talk("away", 2)
        finally:
            self.app.ask("foreground")
        self.app.find_any(names=["Leave call", "Back to the call"])
        return {**heard, "ok": heard["ok"] and not shown, "app on the screen meanwhile": shown}

    def sizes(self, sizes):
        """The window at several sizes: no button lies outside of it."""
        told, good = {}, True
        for width, height in sizes:
            real = self.app.ask("size", width=width, height=height)
            time.sleep(2)
            self.app.look(f"size-{width}x{height}")
            screen = self.app.ask("view", quiet=True)["screen"]
            left = screen.get("x", 0)
            items = self.app.visible()
            outside = [i["name"][:40] for i in items if i["role"] == "button" and (i["x"] + i["w"] > left + screen["width"] + 2 or i["x"] < left - 2)]
            told[f"{width}x{height}"] = {"really": real, "things": len(items), "buttons outside": outside[:5]}
            good = good and bool(items) and not outside
        return {"ok": good, **told}

    def reader(self):
        """What a screen reader is told: every button has a name, the call's buttons are there, and so is the message menu. Fields without a name are told, too."""
        acts.to_call(self.app)
        on_call = self.app.tree("reader-call")["items"]
        calls = [i["name"].split("\n")[0] for i in on_call if i["role"] == "button"]
        missing = [name for name in ("Mute", "Deafen", "Turn on camera", "Share a screen", "Leave call") if name not in calls]
        text = self.line()
        acts.open_channel(self.app)
        acts.write(self.app, "general", text)
        in_channel = self.app.tree("reader-channel")["items"]
        nameless = {role: list(dict.fromkeys(tuple(round(i[k]) for k in "xywh") for i in on_call + in_channel if i["role"] == role and not i["name"].strip())) for role in ("button", "field")}
        before = set(acts.names(self.app))
        self.app.tap(name=text, button=3)
        time.sleep(1.5)
        menu = [n for n in acts.names(self.app) if n and n not in before and len(n) < 40]
        self.app.tree("reader-menu")
        self.app.look("message-menu")
        self.app.key(key="Escape")
        return {"ok": not nameless["button"] and not missing and any("Reply" in n for n in menu), "things": [len(on_call), len(in_channel)], "missing in the call": missing,
                "without a name": nameless, "message menu": menu[:14]}

    def cost(self, seconds=15):
        """Processor and memory of the app in the call, over some seconds."""
        self.on_call()
        before, begin = {f.name: f.ask("cost") for f in self.both}, time.time()
        time.sleep(seconds)
        passed = time.time() - begin
        told = {}
        for friend in self.both:
            now, old = friend.ask("cost"), before[friend.name]
            told[friend.name] = {"cores": round((now["cpu_s"] - old["cpu_s"]) / passed, 2), "memory_mb": now["memory_mb"]}
        told["machine busy"] = round(1 - (now["idle_s"] - old["idle_s"]) / passed / now["cores"], 2)
        return told
