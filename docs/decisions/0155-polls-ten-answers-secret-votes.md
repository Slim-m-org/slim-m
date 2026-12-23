<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0155 - Polls take two to ten answers, and votes stay secret

Status: accepted
Date: 2026-12-23

## Context

Discord's polls take up to ten answers and can let each person vote for several.
A copied server and its bots expect the same.

## Decision

- A poll has two to ten answers, and one or several votes for each person when its author wants that.
  That holds for people and for bots, on both APIs.
- More than ten answers are refused rather than cut down, because people would then answer another question than the one asked.
- Who voted for what is told to nobody but the voter.
  Bots get totals and their own vote, also for a poll they made.

## Consequences

- A bot that needs the list of voters does not work here.
- An app from before this sends one vote, and is refused where its person already has several, so no vote is dropped unseen.
- Whether a bot may see the votes in a poll it asked itself, if the poll says so, is open for the owner.
