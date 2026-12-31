# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The start pages of the website: one question on a page, and the answers so far are the address.

`/start/own-bot/server/` is "start my own", "bring a Discord server", "my own bot", "own hardware".
So a sent link, the back button and a browser without scripts all keep the choices.
"""
import hashlib
import html
import re
import tomllib
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlencode, urlsplit

import site_art
import site_choice
import site_shell as shell
import start_words as words
from site_marks import MARKS, mark

ROOT = Path(__file__).resolve().parents[2]
START = ROOT / "deploy/start"


@dataclass(frozen=True)
class Switches:
    hosting: bool = False
    our_bot: bool = False
    slack: bool = False
    signup: str = ""
    plans: str = ""
    invited: str = ""


@dataclass(frozen=True)
class Way:
    """How somebody comes to their Space: the name in the address, and what the sign-up is told."""

    name: str
    back: str
    hints: dict[str, str]

    @property
    def origin(self) -> str:
        return self.hints["from"]


def read_switches(path: Path) -> Switches:
    given = Switches(**tomllib.loads(path.read_text(encoding="utf-8")))
    if given.our_bot and not given.hosting:
        raise ValueError("our_bot needs hosting: our bot writes into a Space we host")
    if given.hosting:
        for name in ("signup", "plans"):
            address = getattr(given, name)
            if not re.fullmatch(r"(https://[\w.-]+)?/[\w./-]*", address):
                raise ValueError(f"hosting is on, so {name} has to be an https address or a path")
    if given.invited and not re.fullmatch(r"https://[\w.-]+/", given.invited):
        raise ValueError("invited has to be the https address of a site")
    return given


def policy_host(switches: Switches) -> str:
    """What `connect-src` in nginx.conf has to allow for the plans, or nothing."""
    if not switches.hosting:
        return ""
    address = urlsplit(switches.plans)
    return f"https://{address.netloc}" if address.netloc else "'self'"


def ways(switches: Switches) -> list[Way]:
    found = [Way("fresh", "/start/own/", {"from": "fresh"})]
    if switches.slack:
        found.append(Way("slack", "/start/own/", {"from": "slack"}))
    asked = "/start/discord/" if switches.our_bot else "/start/own/"
    if switches.our_bot:
        found.append(Way("our-bot", asked, {"from": "discord", "bot": "ours"}))
    found.append(Way("own-bot", asked, {"from": "discord", "bot": "own"}))
    return found


def first_step(way: Way, switches: Switches) -> str:
    return f"/start/{way.name}/" if switches.hosting else f"/start/{way.name}/server/"


def step(path: str, backs: dict[str, str]) -> str:
    """Where a page stands among the questions, or nothing while the routes from here differ in length."""
    def depth(page: str) -> int:
        return 1 + depth(backs[page]) if backs.get(page, "/") != "/" else 1

    def ends(page: str) -> set[int]:
        after = [other for other, back in backs.items() if back == page]
        return set().union(*map(ends, after)) if after else {depth(page)}

    last = ends(path)
    return f"Step {depth(path)} of {last.pop()}" if len(last) == 1 else ""


def answers(rows: list[tuple[str, str, str, str]]) -> str:
    items = "\n".join(
        f'<li><a class="tile" href="{html.escape(href)}">{mark(name) if name in MARKS else shell.icon(name)}'
        f"<span><strong>{title}</strong><span>{line}</span></span></a></li>"
        for href, name, title, line in rows
    )
    return f'<ul class="tiles">\n{items}\n</ul>'


def files(switches: Switches, site: Path) -> dict[str, str]:
    """Every file the switches ask for, by its path below the site's folder."""
    found: dict[str, str] = {}
    backs: dict[str, str] = {}
    waiting: dict[str, Callable[[], str]] = {}
    if switches.hosting:
        for name in ("plans.js", "plans.css"):
            found[f"home/{name}"] = (START / name).read_text(encoding="utf-8")

    def stamped(name: str) -> str:
        text = found.get(name)
        data = text.encode() if text is not None else (site / name).read_bytes()
        return f"/{name}?v={hashlib.sha256(data).hexdigest()[:8]}"

    def add(path: str, title: str, question: str, body: str, *, art, lead: str = "", back: str = "",
            scripts: tuple[str, ...] = (), styles: tuple[str, ...] = (), choice: tuple[str, ...] = ()) -> None:
        head = [f'<link rel="stylesheet" href="{stamped(f"home/{n}.css")}">' for n in ("site", *styles)]
        head += [f'<script src="{stamped(f"home/{n}.js")}" defer></script>' for n in scripts]
        if choice:
            head.append(site_choice.script(choice).replace("/home/choice.js", stamped("home/choice.js")))
        if back:
            backs[path] = back
        waiting[path] = lambda: words.PAGE.format(
            title=title, about=words.ABOUT, address=path, head="\n".join(head), menu=shell.menu(path), foot=shell.foot(path),
            board=shell.head(question, lead, art(), back=back, step=step(path, backs)), body=body)

    add("/start/", "Get started with slim-m", "What would you like to do?", answers([
        ("/start/join/", "join", "Join a Space", "I have an invite."),
        ("/start/own/", "own", "Start my own", "New, or moved from " + ("Discord or Slack." if switches.slack else "Discord.")),
        ("/app/", "look", "Try the official Space", "Look around first."),
    ]), art=site_art.start, lead=words.WHAT_IS_A_SPACE, back="/")
    add("/start/join/", "Join a Space on slim-m", "Join a Space", words.JOIN,
        art=site_art.join, lead=words.JOIN_LEAD, back="/start/", scripts=("start", "open-app"))
    add("/start/app/", "Get the slim-m app", "Get the app", words.app(),
        art=site_art.app, lead="For Linux, Windows, Mac, iPhone, iPad and Android.", choice=words.SYSTEM_NAMES)

    ways_in = ways(switches)
    fresh, own_bot = ways_in[0], ways_in[-1]
    discord = "/start/discord/" if switches.our_bot else first_step(own_bot, switches)
    moving = [(discord, "discord", "From Discord", "Channels, roles, emoji and old messages.")]
    if switches.slack:
        slack = next(way for way in ways_in if way.origin == "slack")
        moving.append((first_step(slack, switches), "slack", "From Slack", "Channels and old messages, from an export file."))
    moving.append((first_step(fresh, switches), "own", "No, start fresh", "A new, empty Space."))
    add("/start/own/", "Start your own Space on slim-m", "Are you bringing a group with you?",
        answers(moving), art=site_art.own, lead=words.COPY_NOTE[switches.slack], back="/start/")
    if switches.our_bot:
        add("/start/discord/", "Bring your Discord server to slim-m", "Which bot should copy your server?", answers([
            ("/start/our-bot/", "ours", "Our bot", "Recommended. Add it to your server and we do the rest."),
            ("/start/own-bot/", "bot", "My own bot", "Create one on Discord with a short guide."),
        ]) + words.BOT_NOTE, art=site_art.own, back="/start/own/")
    for way in ways_in:
        before = way.back
        if switches.hosting:
            before = f"/start/{way.name}/"
            server = "/start/own-bot/server/" if way.name == "our-bot" else f"{before}server/"
            free = "Free. You use your own bot to copy your server." if way.name == "our-bot" else "Free. You set it up and keep it running."
            add(before, "Where your slim-m Space runs", "Where should your Space run?", answers([
                (f"{before}plan/", "cloud", "Hosted by us", "Nothing to install. Pay by month or by year."),
                (server, "server", "On my own hardware", free),
            ]), art=site_art.places, back=way.back)
            add(f"{before}plan/", "A plan for your slim-m Space", words.PLAN_QUESTION,
                art=site_art.plan, body=words.plans(f"{switches.signup}?{urlencode(way.hints)}", switches.plans), lead=words.PLAN_LEAD if way.origin == "fresh" else words.PLAN_LEAD_MOVING,
                back=before, scripts=("plans",), styles=("plans",))
        if way.name == "our-bot":
            continue
        def guide(on: str, hints: dict[str, str] = way.hints) -> str:
            return f"/host/?{urlencode({**hints, 'on': on})}"

        invited = [(switches.invited, "join", "Hosted by us", "A private test for now. You need an invite code.")]
        add(f"/start/{way.name}/server/", "Run your own slim-m Space", "Where will it run?", answers([
            (guide("rented"), "cloud", "A rented server", "A few euros or dollars a month, plus a domain name. The easiest way to start."),
            (guide("home"), "home", "A computer at home", "You'll need to open ports on your router."),
            (guide("try"), "try", "Just trying it out", "On this computer, just for you, without calls."),
            *(invited if switches.invited and not switches.hosting else []),
        ]) + words.SERVER_ASIDE[way.origin], art=site_art.places, lead=words.SERVER_LEAD[way.origin], back=before)
    # The count needs the whole tree, so the pages are written last.
    found.update({f"{path[1:]}index.html": shell.finished(write()) for path, write in waiting.items()})
    return found
