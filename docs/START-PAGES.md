<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# The start pages

`/start/` on the website asks one question on a page, and the answers so far are the address.
`/start/own-bot/server/` means: start my own, moving from Discord, with my own bot, on my own hardware.
So the back button, a sent link and a browser without scripts all keep the choices.

## One system

Every page has the same menu, the same head (a strip of the canvas board with one drawing), the same left edge and the same foot.
Nobody copies them by hand.
A page in `deploy/site` holds places like `<!--shell:menu--><!--/shell:menu-->`, and `scripts/build-start-pages.py` fills them.
The list beside a guide is made from the headings of its sections, so a new `<section id="..." aria-labelledby="...">` shows up there by itself.
`scripts/lib/test_site_shell.py` fails when a page leaves the system.

The style is written in `deploy/style/`, in the order of the numbers, and joined into `deploy/site/home/site.css`.
Each part exists once: button, panel, choice (links that swap boxes), tile (an answer you click), list, closed rows, steps, table, note, code.
Use one of them before making a new one.
There are three sizes of heading, seven steps of space and two corners, all named at the top of `1-base.css`.

`/start/app/` shows one system.
`home/choice.js` names it on the root before the first paint: the one in the address (`#mac`) or else the one the browser reports.
Without a script, or when the system is unknown, the page is a list of all five.
The host guide uses the same part.
It asks "Your system" above "What you need".
What differs by system is in `deploy/start/host-systems.toml`: `tried`, the line under the choice, and `install`, the box that installs Docker.
Only a system the whole guide was tried on goes in there; the page has one line without a promise for all others.
The choice has its own address (`/host/#debian`) and the browser remembers it.
Without a script every box is there under the name of its system.
To add one, copy the block, fill in its texts, run the build script and add its commands to `OWN` in `scripts/lib/test_guide_facts.py`.
A new place that differs is a new key in every block and a `<!--system:key--><!--/system:key-->` in the page.
The page names no system outside those places, and `scripts/lib/test_site_choice.py` checks it.
The first step links Docker's own guide for the system, and the box after it adds Git and the docker group.
Where Docker has no guide (openSUSE Leap, Arch) a box installs it from the distribution.
The systems have no marks in the host guide, because Canonical asks for written permission before the Ubuntu one is used (read on 2026-12-26).
The marks of the systems are from Simple Icons (CC0), the Windows panes are drawn by hand.
The question where somebody moves from shows the marks of Discord and Slack (`scripts/lib/site_marks.py`), which the owner decided on 2026-12-26.
The same two marks are on the switch at the top of `/move/` and `/move/slack/`.
Discord asks for permission before its marks are used and Slack for its own unaltered logo, so they stay in their own shape and colours, name the service and nothing else, and every page that shows one says whose they are.
`test_site_shell.py` checks that.

The start pages say "Step 2 of 3" beside Back.
`start_pages.py` counts it from the way the pages lead back, and leaves it out where the routes from a page differ in length.

The host guide shows one path.
`home/kept.js` takes it from the address (`?on=home`, or `#home`) and else shows a rented server, with the other two behind the cards.
`/host/?on=all` shows everything, and so does a browser without scripts.

On a phone the menu's "Get started" is plain, so the page has the one solid button.
The drawings are only there from 64rem on.
At a height of 96 px their words cannot be read, tried on 2026-12-26.

The name slim-m never breaks at its hyphen: `site_shell.unbroken` wraps it in the text of every page.
Write it plainly in a page and run the build script.

## Links

Every address outside the website stands once, with a name, in `deploy/start/links.toml`.
A page writes `<a data-link="docker.ubuntu">`, and the build script adds the address as a plain `href`.
Where the address itself is shown, as in `git clone`, it is `<span data-link-text="repo.clone">`.

To change a link, change its line there, run `scripts/build-start-pages.py` and copy the pages.
If the repository moves, `repository` at the top of the file is the only line to change.
To add one, add a line, use its name in a page and run the script.
`--check` names an address without a name, an unknown name, one that no page uses, and a page that is behind the list.
The apps are always linked as `/get/<system>`, never as a file of one release.

`scripts/check-site-links.py` follows every link, and `--internal` needs no network.
That part is also a test, so a renamed heading in `docs/` that the website links to fails in the pull request.
The `site-links` workflow runs all of it once a week.

The version in the host guide is `<span data-version>`.
`home/version.js` asks `/version` on the same host and puts a newer number there; the written one stays when that fails.
"0.134.0 or newer" and the like are facts and stay as they are.

## What is where

| File | What it is |
| --- | --- |
| `deploy/start/switches.toml` | The switches, and the sign-up's addresses |
| `scripts/lib/start_pages.py` | Which pages exist, and where each answer leads |
| `scripts/lib/start_words.py` | The markup and the texts |
| `scripts/lib/site_shell.py` | The menu, the head, the list beside a guide, the foot, the icons and marks |
| `scripts/lib/site_art.py` | The drawings in the heads |
| `deploy/style/` | The style of the whole site, in six files |
| `deploy/start/plans.js`, `plans.css` | The plan step, copied into the site only while hosting is on |
| `scripts/lib/start_slack.py`, `deploy/start/slack-guide.html` | The guide at `/move/slack/` and what other pages say with and without it |
| `scripts/lib/compare_table.py` | What comes over, on `/move/` from Discord and on `/move/slack/` from Slack, with the reason in the row, and where each was read |
| `deploy/site/start/` | The pages, written by `scripts/build-start-pages.py`, never by hand |
| `deploy/site/home/start.js` | Reads a pasted invite; nothing that is typed leaves the browser |
| `deploy/site/home/open-app.js` | Shows "Nothing opened?" under "Open in app"; a copy of the server's `crates/slimm-server/src/http/open_app.js` |
| `deploy/site/home/choice.js` | Which system is shown, on get the app and in the host guide |
| `deploy/start/host-systems.toml` | The boxes of the host guide that differ by system |
| `scripts/lib/site_choice.py` | The links to choose a system with and the boxes they swap |
| `deploy/site/home/rail.js` | Marks the section being read in the list beside a guide |
| `deploy/site/home/copy.js` | A copy button on every box whose label starts with "Command" |
| `deploy/start/links.toml`, `scripts/lib/site_links.py` | The addresses outside the website, and what writes them into the pages |
| `scripts/lib/site_link_check.py` | Follows the links, for the test and for `scripts/check-site-links.py` |
| `deploy/site/home/version.js` | The version of the server in the host guide |
| `deploy/site/home/kept.js` | Shows one path of the host guide, from the answers or the cards |

After a change run `scripts/build-start-pages.py`.
`scripts/lib/test_start_pages.py` fails when the pages are not what the switches say, and walks every link in every state.

## What the host needs

The site's router has to send `/start` to the site container, next to `/host` and `/move`; until then the slim-m server answers 404 there.
Do that before copying the pages, and use the same rule for both host names, since `/support` on the older one links to `/host/` and `/start/` too.
The full rule is in [APP-STORE.md](APP-STORE.md#the-first-launch).
Changed labels need `docker compose up -d` for the service, a restart does not pick them up.
Its policy allows `connect-src 'self'`, for the version in the host guide.

## The switches

- `hosting` adds "Hosted by us" and the plan step.
- `our_bot` adds "Our bot". It writes into a Space we host, so it needs `hosting` too.

- `slack` adds "Slack" to "Where are you moving from?", the guide at `/move/slack/`, the switch on `/move/`, and a line each on the homepage and `/host/`.

`slack` is on, the other two are off. A choice that is off is not hidden in a page, it is not in `deploy/site` at all.

To switch one on:

1. Set it in `switches.toml`. For hosting also set `signup` (the sign-up page) and `plans` (the address that answers with the plans).
2. If hosting is on, add the host of `plans` to `connect-src` in the policy in `deploy/site/nginx.conf`. The test says so if it is missing.
3. Run `scripts/build-start-pages.py`, then copy the site as [APP-STORE.md](APP-STORE.md#updating-the-page) describes.

While hosting is off, `invited` in `switches.toml` is the address where somebody with an invite code starts a Space in the private test. It stands as the last answer to "Where will it run?". An empty value takes it away.

To switch it off again, do the same backwards, and delete `start/` on the host before copying, since copying alone leaves the old pages there.

`slack` has been on since client 0.167.0, the first with the import.
It also fills the `<!--slack:name-->` places in `index.html`, `move/index.html` and `host/index.html`, so copy those too, and `move/slack/`.
When switching it off, delete `move/slack/` on the host.

The facts about Slack were read on 2026-12-25 on the pages listed under `[slack]` in `deploy/start/links.toml`.
Read them again from time to time, since Slack changes its menus and limits.

## What the sign-up gets and gives

A person goes on by a plain link: `<signup>?from=discord|slack|fresh&bot=ours|own&people=N&plan=<id>&every=month|year`.
All of these are hints.
`bot` is only there with `from=discord`, and `people` only if a size was chosen.
It is the number of people who are active in a normal week (10, 25, 50, 100, 150, or 151 for "More"), not the member count.

`plans` answers with JSON, the smallest plan first.
Prices never stand in this repository.

```json
{
  "contact": "an address for people who need more, or null",
  "calls": true,
  "plans": [
    {
      "id": "small", "name": "Small", "month": "0 EUR", "year": "0 EUR",
      "good_for": 25, "storage": "10 GB", "in_call": 10,
      "backups": "All the time", "second_copy": "No"
    }
  ]
}
```

`good_for` counts active people.
The texts are shown as they come.
Without a `contact` there is no "Need more?", and while `calls` is false "(coming)" stands behind the number of people in a call.

The page marks the first plan whose `good_for` is at least the chosen size, and puts it first on a phone.
A number above the largest plan shows "Need more?" with the mail address first.
If the answer does not come or has another shape, it links to the sign-up instead.
Without scripts a size is a link to the sign-up too.
