# Documentation

Where everything in `docs/` is, and which file to open first.
Tasks and the backlog live on the Planka board, not here; these files hold the reasoning, the runbooks and the reference.

## Start here

1. [DEVELOPING.md](DEVELOPING.md): clone to everything running, and every check CI runs, locally.
2. [ARCHITECTURE.md](ARCHITECTURE.md): a ten minute tour of the code.
3. [BRIEF.md](BRIEF.md): what slim-m is for and what it deliberately is not.
4. [decisions/](decisions/README.md): why things are the way they are; read the record before changing what it decided.
5. [design/design-language.md](design/design-language.md) and [design/desktop-vs-mobile.md](design/desktop-vs-mobile.md) before any UI change.
   [design/screen-reader-tree.md](design/screen-reader-tree.md) before adding an overlay or a tooltip.

## Using and running slim-m

- [INSTALL.md](INSTALL.md): installing the app on each platform.
- [OPERATING.md](OPERATING.md): running a server, every setting, two-factor, modules, webhooks, bots, updating.
- [TROUBLESHOOTING.md](TROUBLESHOOTING.md): problems by symptom.
- [self-host-walkthrough.md](self-host-walkthrough.md): a timed run of the whole self-hosting path on a clean machine, and what it found.
- [sizing.md](sizing.md): how big a machine a deployment needs.
- [prod-voice-topology.md](prod-voice-topology.md): how call media reaches the live deployment, where it differs from the shipped compose.
- [capacity-guidance.md](capacity-guidance.md): how the setup screen turns cores, memory and disk into a range of people.
- [PRODUCT.md](PRODUCT.md): what the app does today.
- [data-export-format.md](data-export-format.md): what a data export or space export archive holds, for anyone reading or importing one.
- [discord-compat/guide.md](discord-compat/guide.md): for the owner of a discord server, from nothing to a copied community.
- [slack-import.md](slack-import.md): moving a Slack workspace here from its export file: what comes over, what does not, and how it works.
- [join-checks.md](join-checks.md): what a new account can be asked to do before it is in, for the app and for who runs a Space.
- [call-encryption.md](call-encryption.md): the specification of end-to-end encrypted calls, not built yet.
- [portal.md](portal.md): running the sign-in portal that lets servers link Discord and Slack accounts without applications of their own.
- [discord-compat/link.md](discord-compat/link.md): keeping a copied Space in step with its Discord server, for whoever runs the Space.
- [discord-compat/mapping.md](discord-compat/mapping.md): what a copied Discord server becomes here, field by field; [design.md](discord-compat/design.md) says how it works, [speed.md](discord-compat/speed.md) how long it takes and [import-screens.md](discord-compat/import-screens.md) what its screens need.
- [bots/adding-a-bot.md](bots/adding-a-bot.md): running one of our bots with the compose file the app writes.
- [bots/building-bots.md](bots/building-bots.md), [modules/](modules/README.md) and [webhooks/pointing-tools-at-slim-m.md](webhooks/pointing-tools-at-slim-m.md): extending a deployment.

## Working on the code

- [DEVELOPING.md](DEVELOPING.md): setup, commands and local gates.
- [ci.md](ci.md): every workflow, what it gates and when it runs; [CHANGING-CI.md](CHANGING-CI.md) before editing one.
- [e2e.md](e2e.md): the end-to-end harness (real LiveKit, server and two browsers).
- [soak-harness.md](soak-harness.md): hours of a desktop session in minutes, and a report of what the app still holds at the end.
- [RELEASING.md](RELEASING.md): the release runbook; [APP-STORE.md](APP-STORE.md) for the iOS listing and review.
- [START-PAGES.md](START-PAGES.md): the website's start pages, their two switches, and what the sign-up gets.
- [dependencies.md](dependencies.md): why each dependency is there.
- [internals.md](internals.md): how and why individual modules work, moved out of long doc comments.
- [search.md](search.md): the message search grammar (`from:`, `in:`, `has:`, dates) and where each part lives.
- [window-states.md](window-states.md): what keeps updating in a focused, unfocused and hidden window, and why a hidden one needs synchronous listeners.
- [notifier-migration.md](notifier-migration.md): why new StateNotifiers are gated, and the plan to move the 69 existing ones to Notifier.
- [video-quality.md](video-quality.md) and [voice-input-gate.md](voice-input-gate.md): how call media is tuned.
- [stopped-tracks.md](stopped-tracks.md): how a stopped share or camera gives its memory back, and what breaks it.
- [agents/job-template.md](agents/job-template.md): the job file format for agent work.

## Product direction

- [BRIEF.md](BRIEF.md), [STRATEGY.md](STRATEGY.md) and [ROADMAP.md](ROADMAP.md): the brief, the implementation strategy and the phases.
- [OPEN-QUESTIONS.md](OPEN-QUESTIONS.md): things that need the owner, a device or an account to settle.
- [os_backlog/](os_backlog/README.md): known issues per platform.
- [BETA-TESTERS.md](BETA-TESTERS.md) and [PHONE-TESTER-CHECKLIST.md](PHONE-TESTER-CHECKLIST.md): briefing and checklists for testers.

## Reference and history

- [decisions/](decisions/README.md): architecture and product decision records.
- [discord-compat/design.md](discord-compat/design.md): moving a server from Discord and running its bots here, with the [operations served](discord-compat/operations.md), [what clients send for commands](discord-compat/client-commands.md), [the screens for moving a server](discord-compat/move-screens.md) and [what a host can start by itself](discord-compat/hosted-move.md).
- [design/](design/): the design language, layout rules, wording and earlier explorations.
- [design/sounds.md](design/sounds.md): the interface sounds, what each is for and how to regenerate them.
- [design/errors-and-status.md](design/errors-and-status.md): where a field error, a form failure, transient status and a banner each go.
- [research/](research/README.md): research notes, some superseded; the index says which.
- [reports/](reports/): point-in-time reviews (screen inventories, performance).
- [BACKLOG.md](BACKLOG.md), [IMPLIED-GAPS.md](IMPLIED-GAPS.md) and [phase3-notes.md](phase3-notes.md): historical planning notes from before the Planka board; kept for their reasoning, not as a task list.
