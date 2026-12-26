# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The markup and texts of the start pages. `start_pages.py` decides which of them are used."""
import html

APP_STORE = "https://apps.apple.com/app/id6794496135"
NOTES = "https://github.com/Slim-m-org/slim-m/blob/main/docs/INSTALL.md"

# Lucide icons, ISC licence.
ICONS = {
    "back": '<path d="m12 19-7-7 7-7M19 12H5"/>',
    "join": '<path d="M21.2 8.4c.5.38.8.97.8 1.6v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V10a2 2 0 0 1 .8-1.6l8-6a2 2 0 0 1 2.4 0l8 6Z'
            'M22 10l-8.97 5.7a1.94 1.94 0 0 1-2.06 0L2 10"/>',
    "own": '<circle cx="12" cy="12" r="10"/><path d="M8 12h8M12 8v8"/>',
    "file": '<path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7ZM14 2v4a2 2 0 0 0 2 2h4"/>',
    "copy": '<path d="M5 12h14M12 5l7 7-7 7"/>',
    "ours": '<path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/>',
    "cloud": '<path d="M17.5 19H9a7 7 0 1 1 6.71-9h1.79a4.5 4.5 0 1 1 0 9Z"/>',
    "bot": '<path d="M12 8V4H8M2 14h2M20 14h2M15 13v2M9 13v2"/><rect width="16" height="12" x="4" y="8" rx="2"/>',
    "server": '<rect width="20" height="8" x="2" y="2" rx="2"/><rect width="20" height="8" x="2" y="14" rx="2"/>'
              '<path d="M6 6h.01M6 18h.01"/>',
    "home": '<path d="M15 21v-8a1 1 0 0 0-1-1h-4a1 1 0 0 0-1 1v8M3 10a2 2 0 0 1 .709-1.528l7-5.999a2 2 0 0 1 2.582 0l7 5.999'
            'A2 2 0 0 1 21 10v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
    "try": '<path d="M14 2v6a2 2 0 0 0 .245.96l5.51 10.08A2 2 0 0 1 18 22H6a2 2 0 0 1-1.755-2.96l5.51-10.08A2 2 0 0 0 10 8V2'
           'M6.453 15h11.094M8.5 2h7"/>',
}


def icon(name: str) -> str:
    return f'<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">{ICONS[name]}</svg>'


HEADER = """<header class="top">
<div class="wrap">
<a class="brand" href="/">
<svg viewBox="4 4 24 24" fill="currentColor" aria-hidden="true"><circle cx="9" cy="9" r="3.2"/><circle cx="21" cy="9" r="3.2"/><circle cx="9" cy="21" r="3.2"/><rect x="15" y="15" width="11" height="11" rx="3.5"/></svg>
slim-m</a>
<nav aria-label="Pages">
<a class="more" href="/move/">Move from Discord</a>
<a class="more" href="/host/">Host your own</a>
<a href="/start/app/">Get the app</a>
</nav>
</div>
</header>"""

FOOTER = """<footer>
<div class="wrap">
<ul>
<li><a href="/">Home</a></li>
<li><a href="/move/">Move from Discord</a></li>
<li><a href="/host/">Host your own</a></li>
<li><a href="/support">Support</a></li>
<li><a href="/privacy">Privacy</a></li>
<li><a href="https://github.com/Slim-m-org/slim-m">Source</a></li>
<li><a href="https://github.com/Slim-m-org/slim-m/blob/main/LICENSE">License</a></li>
</ul>
</div>
</footer>"""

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
<body class="start-page">
<a class="skip" href="#main">Skip to the page</a>
{header}

<main id="main">
<div class="ask">
{back}<h1>{question}</h1>{lead}
{body}
</div>
</main>

{footer}
</body>
</html>
"""

WHAT_IS_A_SPACE = """
<p class="aside">A Space is your group's own place, with its own channels, calls and members.</p>"""

COPY_NOTE = """
<p class="aside">Your Discord server stays as it is. <a href="/move/">What gets copied</a></p>"""

COPY_NOTE_SLACK = """
<p class="aside">Your Discord server or Slack workspace stays as it is. What gets copied: <a href="/move/">from Discord</a>, <a href="/move/slack/">from Slack</a>.</p>"""

BOT_NOTE = """
<p class="aside">Either way, the bot only reads, and only the Discord server's owner can approve the copy. Our bot doesn't keep any messages. They go straight into your Space.</p>"""

JOIN = """<form class="paste" id="paste" hidden novalidate>
<label for="invite">Paste your invite link or the address of the Space</label>
<div class="line">
<input id="invite" type="text" inputmode="url" autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="chat.example.com/invite/..." aria-describedby="wrong">
<button class="btn main" type="submit">Continue</button>
</div>
<p class="wrong" id="wrong" role="alert"></p>
</form>
<noscript><p class="aside">Open your invite link in this browser to see the Space and join.</p></noscript>
<section class="found" id="found" hidden aria-labelledby="found-title">
<h2 id="found-title" tabindex="-1"></h2>
<div class="choices" id="choices"></div>
<p id="found-note"></p>
</section>
<section class="else">
<h2>No invite?</h2>
<p>Ask the person who runs the Space for one. Or join the <a href="/app/">official Space</a>. Anyone can make an account there, right in the browser.</p>
</section>"""

APP = f"""<ul class="systems-list" id="systems">
<li data-system="windows"><h2>Windows</h2>
<a class="btn" href="/get/windows">Download for Windows</a>
<p>The app isn't signed yet, so Windows shows "Windows protected your PC". Click <strong>More info</strong>, then <strong>Run anyway</strong>.</p></li>
<li data-system="macos"><h2>Mac</h2>
<a class="btn" href="/get/macos">Download for Mac</a>
<p>The app isn't signed yet, so macOS blocks it the first time:</p>
<ol>
<li>Open the app and close the warning.</li>
<li>Go to <strong>System Settings</strong>, <strong>Privacy &amp; Security</strong>, and scroll down.</li>
<li>Click <strong>Open Anyway</strong>, then <strong>Open</strong>.</li>
</ol></li>
<li data-system="ios"><h2>iPhone and iPad</h2>
<a class="btn" href="{APP_STORE}">Open the App Store</a></li>
<li data-system="android"><h2>Android</h2>
<a class="btn" href="/get/android">Download for Android</a>
<p>Android asks whether your browser may install apps. Allow it, then open the file.</p></li>
<li data-system="linux"><h2>Linux</h2>
<a class="btn" href="/get/linux">Download for Linux</a>
<p>Available as a Flatpak, RPM or tarball.</p></li>
</ul>
<section class="else">
<h2>What's next</h2>
<p>Open your invite link and choose "Open in slim-m". No invite yet? <a href="/start/join/">Join a Space</a></p>
<p>Having trouble? See the <a href="{NOTES}">install notes</a>.</p>
</section>"""

SERVER_LEAD = {
    "fresh": "To invite people, you need a computer that stays on and a domain name.",
    "discord": "First you set up your Space. Then your own bot copies your Discord server into it.",
    "slack": "First you set up your Space. Then you upload your Slack export file into it.",
}
SERVER_ASIDE = {
    "fresh": """
<p class="aside">Want to see it first? Anyone can join the <a href="/app/">official Space</a>.</p>""",
    "discord": """
<p class="aside"><a href="/move/">How copying works</a></p>""",
    "slack": """
<p class="aside"><a href="/move/slack/">How moving from Slack works</a></p>""",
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
<p class="aside" id="copy-note" hidden>A live second copy means that every message is on two machines at once.</p>
<p class="aside" id="straight"><a class="btn" href="{html.escape(signup)}">See the plans</a></p>
</section>"""
