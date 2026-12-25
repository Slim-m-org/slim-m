<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# The start pages

`/start/` on the website asks one question on a page, and the answers so far are the address.
`/start/own-bot/server/` means: start my own, bring a Discord server, with my own bot, on my own hardware.
So the back button, a sent link and a browser without scripts all keep the choices.

## What is where

| File | What it is |
| --- | --- |
| `deploy/start/switches.toml` | The two switches, and the sign-up's addresses |
| `scripts/lib/start_pages.py` | Which pages exist, and where each answer leads |
| `scripts/lib/start_words.py` | The markup and the texts |
| `deploy/start/plans.js`, `plans.css` | The plan step, copied into the site only while hosting is on |
| `deploy/site/start/` | The pages, written by `scripts/build-start-pages.py`, never by hand |
| `deploy/site/home/start.js` | Reads a pasted invite; nothing that is typed leaves the browser |
| `deploy/site/home/kept.js` | Shows only the parts of the host guide that fit the answers |

After a change run `scripts/build-start-pages.py`.
`scripts/lib/test_start_pages.py` fails when the pages are not what the switches say, and walks every link in all three states.

## What the host needs

The site's router has to send `/start` to the site container, next to `/host` and `/move`; until then the slim-m server answers 404 there.
Do that before copying the pages, and use the same rule for both host names, since `/support` on the older one links to `/host/` and `/start/` too.
The full rule is in [APP-STORE.md](APP-STORE.md#the-first-launch).
Changed labels need `docker compose up -d` for the service, a restart does not pick them up.
`nginx.conf` stays as it is while both switches are off.

## The switches

- `hosting` adds "Hosted by us" and the plan step.
- `our_bot` adds "Our bot". It writes into a Space we host, so it needs `hosting` too.

Both are off. A choice that is off is not hidden in a page, it is not in `deploy/site` at all.

To switch one on:

1. Set it in `switches.toml`. For hosting also set `signup` (the sign-up page) and `plans` (the address that answers with the plans).
2. If hosting is on, add `connect-src` with the host of `plans` to the policy in `deploy/site/nginx.conf`. The test says so if it is missing.
3. Run `scripts/build-start-pages.py`, then copy the site as [APP-STORE.md](APP-STORE.md#updating-the-page) describes.

To switch it off again, do the same backwards, and delete `start/` on the host before copying, since copying alone leaves the old pages there.

## What the sign-up gets and gives

A person goes on by a plain link: `<signup>?from=discord|fresh&bot=ours|own&people=N&plan=<id>&every=month|year`.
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
