# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The markup and texts of the start pages. `start_pages.py` decides which of them are used."""
import html

import site_choice
from site_shell import logo

APP_STORE = "https://apps.apple.com/app/id6794496135"
NOTES = "https://github.com/Slim-m-org/slim-m/blob/main/docs/INSTALL.md"

ABOUT = "slim-m is a group chat with voice channels, screen sharing and a canvas the whole call can draw on. Every group has its own Space."

PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<meta name="description" content="{about}">
<link rel="canonical" href="https://slim-m.space{address}">
<meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#1f2226" media="(prefers-color-scheme: dark)">
<meta property="og:type" content="website">
<meta property="og:site_name" content="slim-m">
<meta property="og:url" content="https://slim-m.space{address}">
<meta property="og:title" content="{title}">
<meta property="og:description" content="{about}">
<meta property="og:image" content="https://slim-m.space/home/img/share-board.png">
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="/home/img/icon.svg" type="image/svg+xml">
<link rel="preload" href="/home/fonts/IBMPlexSans-SemiBold.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="/home/fonts/IBMPlexSans-Regular.woff2" as="font" type="font/woff2" crossorigin>
{head}
</head>
<body>
{menu}

<main id="main">
{board}

<div class="wrap page">
{body}
</div>
</main>

{foot}
</body>
</html>
"""

WHAT_IS_A_SPACE = "A Space is your group's own place, with its own channels, calls and members."

COPY_NOTE = 'Your Discord server stays as it is. <a href="/move/">What gets copied</a>'

COPY_NOTE_SLACK = ('Your Discord server or Slack workspace stays as it is. '
                   'What gets copied: <a href="/move/">from Discord</a>, <a href="/move/slack/">from Slack</a>.')

BOT_NOTE = """
<p>Either way, the bot only reads, and only the Discord server's owner can approve the copy. Our bot doesn't keep any messages. They go straight into your Space.</p>"""

WHOSE_MARKS = {
    False: "\n<p class='soft'>Discord is a trademark of its owner. We're not connected with it.</p>",
    True: "\n<p class='soft'>Discord and Slack are trademarks of their owners. We're not connected with either.</p>",
}

JOIN = """<div class="beside">
<div class="panel">
<form id="paste" hidden novalidate>
<label for="invite">Invite link or address of the Space</label>
<div class="line">
<input id="invite" type="text" inputmode="url" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="chat.example.com/invite/..." aria-describedby="wrong">
<button class="btn main" type="submit">Continue</button>
</div>
<p class="wrong" id="wrong" role="alert"></p>
</form>
<noscript><p>Open your invite link in this browser to see the Space and join.</p></noscript>
<section class="found" id="found" hidden aria-labelledby="found-title">
<h2 id="found-title" tabindex="-1"></h2>
<div class="actions" id="choices"></div>
<p id="found-note"></p>
</section>
</div>
<section class="more">
<h2>No invite?</h2>
<p>Ask the person who runs the Space for one. Or join the <a href="/app/">official Space</a>. Anyone can make an account there, right in the browser.</p>
</section>
</div>"""

# The name in the address (#mac), the name a person knows, the download, what the button says, a line, the closed row.
SYSTEMS = (
    ("linux", "Linux", "/get/linux", "Download<span> for Linux</span>",
     f'Other formats: <a href="{NOTES}#other-linux">Flatpak</a> <a href="{NOTES}#fedora">RPM</a> <a href="{NOTES}#other-linux">Tarball</a>', None),
    ("windows", "Windows", "/get/windows", "Download<span> for Windows</span>", "",
     ("Windows shows a warning", """<p>The app isn't signed yet, so Windows shows "Windows protected your PC".</p>
<ol>
<li>Click <strong>More info</strong>.</li>
<li>Click <strong>Run anyway</strong>.</li>
</ol>""")),
    ("mac", "Mac", "/get/macos", "Download<span> for Mac</span>", "",
     ("macOS blocks it the first time", """<p>The app isn't signed yet, so you allow it once:</p>
<ol>
<li>Open the app and close the warning.</li>
<li>Go to <strong>System Settings</strong>, <strong>Privacy &amp; Security</strong>, and scroll down.</li>
<li>Click <strong>Open Anyway</strong>, then <strong>Open</strong>.</li>
</ol>""")),
    ("iphone", "iPhone and iPad", APP_STORE, "Open<span> the App Store</span>", "From the App Store", None),
    ("android", "Android", "/get/android", "Download<span> for Android</span>", "",
     ("Android asks before it installs", "<p>Android asks whether your browser may install apps. Allow it, then open the file.</p>")),
)

SYSTEM_NAMES = tuple(one[0] for one in SYSTEMS)


def system(name: str, title: str, file: str, button: str, line: str, first: tuple[str, str] | None) -> str:
    closed = f"\n<details>\n<summary>{first[0]}</summary>\n{first[1]}\n</details>" if first else ""
    return f"""<section class="system" id="{name}" data-for="{name}" aria-labelledby="{name}-title">
{logo(name)}
<h2 id="{name}-title" tabindex="-1">{title}</h2>
{line and f"<p>{line}</p>"}
<a class="btn" href="{file}">{button}</a>{closed}
</section>"""


def app() -> str:
    rows = "\n".join(system(*one) for one in SYSTEMS)
    others = site_choice.links("Other systems", [(one[0], one[1], logo(one[0])) for one in SYSTEMS], others=True)
    return f"""<div class="beside">
<div>
<div class="panel systems">
{rows}
</div>
{others}
</div>
<section class="more">
<h2>What's next</h2>
<p>Open your invite link and choose "Open in slim-m". No invite yet? <a href="/start/join/">Join a Space</a></p>
<p>Having trouble? See the <a href="{NOTES}">install notes</a>.</p>
</section>
</div>"""


SERVER_LEAD = {
    "fresh": "To invite people, you need a computer that stays on and a domain name.",
    "discord": "First you set up your Space. Then your own bot copies your Discord server into it.",
    "slack": "First you set up your Space. Then you upload your Slack export file into it.",
}
SERVER_ASIDE = {
    "fresh": """
<p>Want to see it first? Anyone can join the <a href="/app/">official Space</a>.</p>""",
    "discord": """
<p><a href="/move/">How copying works</a></p>""",
    "slack": """
<p><a href="/move/slack/">How moving from Slack works</a></p>""",
}

PLAN_QUESTION = "How many people are active in a normal week?"
PLAN_LEAD = "Count the people who write or talk, not everyone who joined."
PLAN_LEAD_MOVING = "Count the people who write or talk. Usually far fewer than the member count."
SIZES = (10, 25, 50, 100, 150)
MORE = SIZES[-1] + 1


def plans(signup: str, source: str) -> str:
    # Without scripts a size goes straight on to the sign-up; plans.js turns it into a choice on the page.
    def to_signup(people: int) -> str:
        return html.escape(f"{signup}&people={people}")

    sizes = "\n".join(f'<li><a href="{to_signup(n)}" data-people="{n}">{n}</a></li>' for n in SIZES)
    return f"""<ul class="sizes" id="sizes" aria-label="Active people">
{sizes}
<li><a href="{to_signup(MORE)}" data-people="{MORE}">More</a></li>
</ul>
<section id="plans" data-plans="{html.escape(source)}" data-signup="{html.escape(signup)}" aria-labelledby="plans-title">
<h2 id="plans-title">Plans</h2>
<p id="plans-note" role="status"></p>
<div id="more" hidden><h3>Need more?</h3><p></p></div>
<ul class="every" id="every" hidden aria-label="Billing">
<li><a href="?every=month" data-every="month">By month</a></li>
<li><a href="?every=year" data-every="year">By year</a></li>
</ul>
<ul class="plan-list" id="plan-list"></ul>
<p id="copy-note" hidden>A live second copy means that every message is on two machines at once.</p>
<p id="straight"><a class="btn" href="{html.escape(signup)}">See the plans</a></p>
</section>"""
