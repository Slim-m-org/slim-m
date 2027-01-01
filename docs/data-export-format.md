# Data export format

What a slim-m export archive holds, for anyone reading one or writing an importer.
The reasoning is in [decision 0084](decisions/0084-data-exports.md).
Format name `slimm-export`, version 1.

## Container

An archive is one uncompressed ustar tar file, named `slimm-<kind>-export-<unix seconds>.tar`.
Entry names are at most 100 bytes and use `/`.
Entries over 8 GiB use the GNU base-256 size field, which GNU tar and bsdtar read.
Entry order is fixed: `manifest.json`, `README.txt`, the sections in the order the manifest lists them, then `attachments/<sha256>` for each indexed file, then `report.json`.
Read `manifest.json` first.

## Rules for readers

- `.jsonl` files hold one JSON object per line, UTF-8, with no blank lines. An empty file means none, not unknown.
- Ids are UUIDs as lowercase hyphenated strings, also inside nested objects and arrays such as `role_ids`, `overwrites` and `forwarded_from`; a missing one is null. Times are unix milliseconds.
- Unknown fields must be ignored. A new field is not a version change.
- A different `format_version` than the one a reader knows must be refused, not guessed at.
- `kind` is `member` or `space`.

## manifest.json

| Field | Meaning |
| --- | --- |
| `format` | Always `slimm-export`. |
| `format_version` | Integer, 1 today. |
| `kind` | `member` or `space`. |
| `created_at` | When the archive was started. |
| `server_version` | The server that wrote it. |
| `files` | Every section: `path`, `format` (`json`, `jsonl` or `binary`), `rows` (a count for `jsonl`, else null) and a one-line `description`. |
| `attachments` | `index` (`attachments.jsonl`) and `directory` (`attachments/`). |
| `not_included` | Plain-language list of what the archive deliberately leaves out. |
| `subject_user_id` | Member exports only: the account the archive belongs to. |
| `space_name` | Space exports only. |

## report.json

`attachments_missing`: sha256 ids the index named whose file had vanished from storage when the archive was written, at most 1000.
The archive is otherwise complete.

## Attachments

`attachments.jsonl` has one row per distinct file: `sha256` (lowercase hex), `size`, `content_type`, `filename`, `full_size`, and in a space export `created_at`.
Its bytes are `attachments/<sha256>`.
The sha256 is the identity: a message names its files by it.
A `full_size` above 0 is what the file weighed when it was sent; a smaller picture was stored in its place, so its bytes do not hash to its name.
Its `filename` is still the one it was sent under, whose ending can name another type than `content_type`.
Files are the stored copy.
When a space keeps originals beside compressed copies, the original is not exported.

## Message rows

Common fields: `id`, `seq` (order within a channel), `content`, `is_encrypted`, `created_at`, `edited_at` (null if never edited), `reply_to_id`, `attachments` (array of `sha256`, `filename`, `content_type`, `size`, `spoiler`, and for a video whose size is known `width` and `height` in pixels as shown).
Only the current text is exported, never edit history.
Deleted messages are never exported.

## Member export (`kind: member`)

| File | Rows |
| --- | --- |
| `profile.json` | `id`, `username`, `display_name`, `pronouns`, `about`, `status_text`, `profile_color_rgb`, `profile_ring` (boolean), `call_tile` (`banner`, `picture`, `color` or `plain`), `call_tile_rgb`, `created_at`, `avatar_updated_at`, `banner_updated_at`, `call_tile_picture_updated_at`, `nickname`, `roles` (`id`, `name`). |
| `settings.json` | `presence_visibility`, `notification_preference`, `has_push_content`, `channel_preferences`, `category_mutes`, `voice_notifications`, `web_app_saves` (what a module's page remembers for the member: `module_id`, `value`, `updated_at`), `web_app_store` (the member's own entries in a module page's store: `module_id`, `shared`, `key`, `value`, `updated_at`), `notification_schedule` (timezone, off-hours mode, snooze, days, allowed members and channels). |
| `space_list.json` | `updated_at`: when the member's locked list of Spaces kept here last changed ([decision 0174](decisions/0174-your-spaces-follow-you.md)). The locked bytes are left out, because an archive ends up in more places than they may; the list itself is in the member's app. Empty when the member keeps no list here. |
| `linked_accounts.jsonl` | `provider`, `external_id`, `username`, `display_name`, `linked_at`, `share_activity` (boolean: whether the member shows what they play there). |
| `messages.jsonl` | The member's own messages, with `channel_id`, `channel_kind` (`text`, `voice` or `dm`), `channel_name` (null for a direct message), `thread_of_message_id`, and `forwarded_from` (ids and time only, no text). |
| `reactions.jsonl` | `message_id`, `channel_id`, `emoji`, `created_at`. |
| `saved.jsonl` | `message_id`, `channel_id`, `saved_at`, `is_own`, and `content` only when `is_own`. |
| `favorites.jsonl` | `id`, `kind` (`gif` or `attachment`), `title`, `created_at`, in the member's order; `gif_url` for a GIF, `attachment_id` and `message_id` for media kept from a message. |
| `notes.jsonl` | The member's private notes: `subject_id`, `subject_username`, `body`, times. |
| `blocks.jsonl` | `blocked_id`, `blocked_username`, `created_at`. |
| `poll_votes.jsonl` | `message_id`, `channel_id`, `position`, `voted_at`, and for a ranked poll `ranking`, the option positions in the order the member ranked them; where a poll takes several votes `ranking` holds every option the member picked. |
| `call_events.jsonl` | `channel_id`, `at`, `kind` (`joined`, `left`, `share_started`, `share_stopped`). |
| `call_times.jsonl` | One row per call the member was in: `channel_id`, `joined_at`, `left_at` (null while the call is on), `alone_ms`. |
| `transcript_lines.jsonl` | What the member said on transcribed calls: `transcript_id`, `channel_id`, `seq`, `at`, `end_at`, `language`, `text`. `end_at` and `language` are null on lines from before they were recorded. |
| `profile/avatar`, `profile/banner`, `profile/call-tile` | The member's own images, when set. |

Never in a member export: other people's messages (including the other side of a direct message), the text of saved messages somebody else wrote, deleted messages, anything in a deleted channel, credentials, sessions, devices, reports, canvas content and anything a moderator did.

## Space export (`kind: space`)

| File | Rows |
| --- | --- |
| `space.json` | `name`, `description`, `join_policy`, `message_retention_days`, `rules_text`, `welcome_message`, `has_welcome`, `icon_updated_at`, `banner_updated_at`. |
| `roles.jsonl` | `id`, `name`, `permissions` (bitmask), `position`, `is_everyone`, `mentionable`, `hoist`, `color` (the nearest index of the role palette), `color_rgb` (the exact colour or null), `created_at`. |
| `categories.jsonl` | `id`, `name`, `position`, `created_at`, `parent_id` (null for a top-level category). Rows are in tree order, so a parent comes before its children. |
| `channels.jsonl` | `id`, `name`, `kind`, `topic`, `position`, `category_id`, `thread_of_message_id`, `slow_mode_seconds`, `default_notification`, `overwrites` (`target_type` `role` or `member`, `target_id`, `allow`, `deny`). |
| `members.jsonl` | `id`, `username`, `display_name`, `is_bot`, `is_webhook`, `is_imported` (stands for somebody from a copied Discord server), `created_at`, `nickname`, `role_ids`. |
| `channels/<channel id>/messages.jsonl` | The channel's or thread's messages, oldest first, with `author_id` (null once the author deleted their account), `posted_as` (the name a webhook or bot chose for this one message, else null), `reactions` (`emoji`, `count`) and `forwarded_from`. Channels with no messages have no file. |
| `pins.jsonl` | `channel_id`, `message_id`, `pinned_by`, `pinned_at`. |
| `emoji.jsonl` | `id`, `name`, `sha256`, `uploader_id`, `created_at`, `bot_id` and `bot_name` (for an emoji only a bot writes with, else null), `copied_name` (what an emoji of another Discord server in copied messages was called there, else null; its `name` is what `content` and `reactions` hold, and `sha256` and `created_at` are null when Discord no longer had its picture). |
| `soundboard.jsonl` | `id`, `name`, `sha256`, `duration_ms`, `emoji` (a standard emoji or a custom emoji's id, null if none), `uploader_id`, `created_at`, `volume` (0 to 1, how loud it is by itself). |
| `space/icon`, `space/banner` | The space images, when set. |

Never in a space export: direct messages, deleted messages or channels, temporary voice rooms, password hashes, sessions, access or bot tokens, two-factor secrets, push endpoints, invites, reports, moderation history, the admin audit log, canvas boards, polls and module data.

## Lifetime

A finished archive can be downloaded for 24 hours and is then deleted.
An account keeps one finished archive per kind; a newer one replaces it.
A build that would not fit in the room set aside for exports fails with a message saying so.
A member export needs the account's password to start, a space export needs ADMINISTRATOR and the password.
