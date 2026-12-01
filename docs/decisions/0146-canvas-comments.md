<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0146 - Comment threads on canvas objects

Status: accepted
Date: 2026-12-01
Extends: 0017, 0127, 0139

## The ask

A coding agent filed this on prod on 2026-11-27 and Nick parked it as a feature rather than a gap, then asked for it on 2026-12-01.
"`POST /channels/{id}/canvas/objects/{object_id}/comments {content}` plus `GET ...?after_seq`, and a `@user` in a comment (or in note text) raising the normal mention notification."
Nick's own pitch for the canvas was something like Figma: people look at a design together, and "questions" come second to the design.

## Decision

An object carries one flat comment thread and a resolved flag on it.
A comment is not a message: it lives in its own tables (`canvas_comments`, `canvas_comment_mentions`, `canvas_comment_resolutions`) and never touches the message path, because a field on `Message` is a field ten places must learn.

- Read needs `VIEW_CHANNEL`, so a spectator reads (0127). Write needs the draw gate: `USE_CANVAS`, no timeout. A moderator (`MANAGE_CANVAS`) deletes anyone's comment; only the author edits.
- Comments are current state beside the op stream, the way locks are. They ride the `canvas_state` version counter and a `canvas.comment.changed` frame, and a reconnecting client rereads the counts and any open thread. There is no `after_seq`: a thread is capped at 500, so one read is the page.
- A soft-deleted object keeps its comments and gets them back on restore. A hard delete of the object, or of the channel, takes them with it by cascade.
- A deleted comment stays as a row with `deleted_at`, so a moderator delete loses nothing. It is not written to `canvas_audit_log`; that log names objects, and a comment delete leaves the row for anyone who needs it.
- A new comment reopens a resolved thread. Anyone with the draw gate may resolve or reopen.
- Account deletion clears `author_id` and keeps the comment, as it does for an object; the account's mention rows go.

## Mentions

The body goes through the same mention resolver a message does, so `@name`, `@everyone`, `@here` and `@[Role]` read the same, narrowed to members who can see the channel and have not blocked the author.
The result is stored as `mentions` on the comment and rides every frame and read, so a client decides what to show a mentioned member with its own mute and do-not-disturb state, the way it does for a message.
The server sends no OS push for a comment mention yet: the push envelope names a message and a seq, and a comment needs a new sealed event the apps would have to learn, including the iOS notification extension. That is a follow-up, not part of this change.

## Client

The object's context menu has a Comment entry. A badge with the count sits on a commented object. The thread opens as a popover beside the object on a pointer and a sheet on touch (desktop-vs-mobile rule 3: information about a thing plus its actions). The composer's mention autocomplete fills the box.
Servers without the `canvas_comments` capability show none of it.

## Rejected

- Comments as messages in a hidden thread channel: moves every message rule onto an object and leaks into search, unread counts and retention.
- A reply tree: one flat thread matches how a design review is read, and a tree can arrive later without breaking this.
