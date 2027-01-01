# The lab: made-up people who use the real app

A made-up person sits at the real slim-m app and uses it through its screen, together with a friend in a browser, on a throwaway Space on the same machine.
Every step is judged by what the *other* side saw or heard.
Nothing here is shipped, and nothing leaves the machine it runs on.

## Playing it

On a rented Mac, started by hand, on the lab branch only.
The workflow takes the place of main's file of that name, because GitHub starts a workflow by hand only when main has a file that is called the same.
It uses no secret and no signing key.
All of the Mac's work is one job, because GitHub sometimes has no Mac to give and then cancels the job after 15 minutes.
`gh run rerun <run> --failed` asks again and keeps what was already built.
Each run keeps its finished parts in the artifact `parts`, and `built_run` takes them over; a part that is not in there is built.

```bash
gh workflow run client-macos-ci.yml --ref lab/apple-mac -f rounds=1 -f steps=1-16
gh workflow run client-macos-ci.yml --ref lab/apple-mac -f rounds=3 -f steps=1-6 -f built_run=<an earlier run>
gh workflow run client-macos-ci.yml --ref lab/apple-mac -f only=keys -f built_run=<an earlier run>
gh workflow run client-macos-ci.yml --ref lab/apple-mac -f only=paste -f rounds=30 -f built_run=<an earlier run>
gh workflow run client-macos-ci.yml --ref lab/apple-mac -f only=first-click -f rounds=5 -f built_run=<an earlier run>
gh workflow run client-macos-ci.yml --ref lab/apple-mac-reader -f only=reader -f rounds=8 -f built_run=<an earlier run>
gh workflow run client-macos-ci.yml --ref lab/apple-mac-reader -f only=reader-new -f rounds=8 -f built_run=<an earlier run>
```

On any PC with Chrome, `espeak-ng` and the server's programs, two browsers play the same story, which tries the lab itself:

```bash
python3 -m venv venv && venv/bin/pip install -r scripts/lab/requirements.txt
venv/bin/python scripts/lab/mac_story.py BUILT OUT --platform web --size 800x633
python3 -m unittest discover -s scripts/lab/tests
```

`BUILT` holds `slimm-server`, `livekit`, `web/` (the web app's bundle) and on a Mac `slimm_app.app`.
`OUT` gets one folder for each round: `events.jsonl` (each act with its time and what was seen), a small picture and the visible names after each step, the whole screen reader tree after a failed one, the app's log, the servers' logs, and what each friend heard.
When a field takes no cursor, the browser friend's folder gets `focus-..-no-cursor.json`: the last 300 moves of the focus on that page, with where each tap landed and who called `focus()` and `blur()`.
`focus-..-worked.json` is the same from a time that went well after a picture.
`only=paste` does just that part, `rounds` times, each on a freshly loaded page and taking turns to paste a picture, pick one from a file or add none; its table and `results.json` tell which kind failed.
A try takes at least 20 s because of the server's limit on uploads, so up to 60 tries fit into the step's time.
`only=first-click` clicks once while another window is the active one, and the same with the window under test active as the control.
It does so in three small native windows (one whose view accepts the first mouse, one whose view refuses it, one that accepts it under a plain view), on three buttons of the app, and on "Stop sharing" with the shared window in front.
Read the table, then `results.json`: "only on a second" means that the first click was swallowed, "not set up" that the window could not be made inactive.
`only=reader` reads the whole tree without a pause for `rounds` minutes (3 to 10) while the two write and react, one begins a reply from a message's menu, sends a picture in it and gets one back, and pictures and the settings open and close.
A menu that is on the screen but not in the tree is counted on its own and does not stop the run.
It counts crashes, updates of the tree that the engine refused (the cause, present from the first minute even when nothing crashes), and acts after which something was missing from the tree; any crash or refusal turns the run red.
It takes the app out of `built_run`; `only=reader-new` builds the app from the branch and takes only the rest from there, so the two compare before and after.

`OUT/private` holds the database and what is on its way, and is never uploaded.

## What is where

| Place | What it does |
| --- | --- |
| `mac_story.py` | the Mac's rounds, step by step, and the table at the end |
| `mac_keys.py` | the same key and menu sequences in TextEdit, a bare Flutter field and our app, as one table |
| `mac_signup.py` | typing on our sign-up page and in bare Flutter forms, screen reader on and off (`only=signup`) |
| `mac_paste.py` | the browser's message box after a picture, many times over (`only=paste`) |
| `mac_first_click.py` | one click into a window that is not the active one: native windows, the app's buttons, "Stop sharing" (`only=first-click`) |
| `mac_reader.py`, `friend/mac_reader.py` | the app while its tree is read without a pause (`only=reader`) |
| `mac_probe.py` | what the helper can see and do on this Mac, tried before the story |
| `slimlab/native.py` | the Space: server, LiveKit and web app as plain programs, on 127.0.0.1 only |
| `slimlab/relay.py` | one friend's own way to the Space, which can be cut, slowed and made lossy |
| `slimlab/acts.py`, `steps.py`, `story.py` | what people do, the sixteen steps, and rounds of them |
| `friend/agent.py`, `driver.py` | a friend's helper and what all platforms share |
| `friend/web.py` | the friend in a browser without a window |
| `friend/focus_log.js` | where that browser's focus went, without keys or typed words |
| `friend/macos.py` and `friend/mac_*.py` | the friend at the Mac app |
| `slimlab/window_checks.py` | what the app's window has to do, see below |
| `friend/voices.py`, `pattern.py` | sentences that can be recognised again, pictures that tell whose they are and when they were drawn |

## How things are found

First in the tree that a screen reader gets.
What is not there within two seconds is looked for in the picture, by its words.
Each answer in `events.jsonl` tells which of the two it was (`"by": "tree"` or `"picture"`).

On a Mac the text fields have no name in the tree, because Flutter leaves it out there.
The friend tells them apart by the words in the field or right above it, and step 13 lists them as fields without a name.
Pale words in a field are lost in a picture of the whole window, so each field is then read alone.
A paste into the address or invite field that leaves the field empty is told in `events.jsonl`, and the text is typed instead.

Pictures are read by macOS' own Vision where that works, and by Tesseract where it does not: a rented Mac has no real graphics card, and Vision's good way needs one.
When pictures cannot be read at all, the friend goes on with the tree alone and says so in what it could not find.

## The app's window

Probe and story both check the untouched app: it still runs 30 s after its start, the window grows from the start picture to full size, the red button hides it with close to tray on and quits with it off, `open -a` brings a hidden window back, and Command and Q quits.
The close to tray choice is written into the app's own preferences with `defaults`, so **the switch in Settings is not tried here**.
A release build prints no log, so a warning of the app about its window cannot be read; where the sign-in buttons lie in the window stands in for it.

## Sounds copied from Discord

The server takes mp3 and wav clips from people, but sounds copied from Discord may be Ogg files.
The friend in the browser therefore plays a plain clip, and the relay hands the Mac app an Ogg file in its place, once with Vorbis and once with Opus.
The words of the clip have to come out of the Mac's loudspeaker.
`mac_probe.py` also asks Apple's player directly, without the app.
`friend/sounds/` holds the same made-up sentence in the three forms, spoken by `espeak-ng`.

## Permissions on a Mac

The app is opened as a double click opens it, so macOS asks in the app's own name.
The friend answers those windows on the screen, and every one is written down with its words (`around` in `events.jsonl`).
One right cannot be given in such a window: recording the screen is switched on in System Settings and needs a new start of the app.
`mac_setup.sh desk` writes that one into the system's own table instead, so **the way through System Settings is not tried here**.

A rented Mac has no camera, so the app is built with one change: `friend/made-up-camera.patch` makes the WebRTC plugin draw a pattern with the friend's number and the time.
How the app chooses, opens and asks for a real camera is therefore not tried either.

## What the relay cannot show

The app's connections break, crawl or lose packets as on a bad line, but the Mac itself still has its network.
What an app does when the *system* tells it that the Wi-Fi went away is not seen here.

## Tools on the runner

| Tool | Version | Licence |
| --- | --- | --- |
| LiveKit server | 1.14.1, built from its pinned commit | Apache-2.0 |
| Playwright for Python | 1.66.1 | Apache-2.0 |
| NumPy | 2.6.0 | BSD-3-Clause |
| Pillow | 13.0.0 | MIT-CMU |
| psutil | 7.2.2 | BSD-3-Clause |
| PyObjC (Quartz, ApplicationServices, Vision) | 13.1 | MIT |
| BlackHole 2ch and 16ch | 0.7.1 | GPL-3.0 |
| SoX | Homebrew's | GPL-2.0-or-later, its library LGPL-2.1-or-later |
| switchaudio-osx | Homebrew's | MIT |
| Tesseract | Homebrew's | Apache-2.0 |

Homebrew installs only its newest version, so the versions really used stand in the log of the step `sound without a loudspeaker`.
Google Chrome and macOS' own `say`, `screencapture` and Vision come with the runner's image.
