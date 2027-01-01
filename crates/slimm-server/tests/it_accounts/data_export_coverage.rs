// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every column that points at a user must have been thought about for a member's export: the file that carries it is named here, or the reason it stays out.
//! Schema-driven like `account_deletion_coverage.rs`, so a new table fails until someone decides; each file is also checked against a real archive.

use crate::support;
use support::exports::{account, world};

#[derive(Debug, Clone, Copy)]
enum Fate {
    /// Written to the member's archive, in this file.
    Exported(&'static str),
    /// Left out, for a reason that has to be written down.
    Excluded(&'static str),
}

const BOT_CONFIG: &str =
    "configuration of a bot, webhook or module the member created, kept out of the first format";
const STAFF_RECORD: &str =
    "a moderation or administration record about what staff did, not the member's own data";
const CREDENTIAL: &str = "a credential, session or security record, never part of a data export";
const DERIVED: &str = "derived or transient state that is rebuilt, not content the member made";
const CANVAS: &str =
    "canvas contributions are not in the first format and are listed under not_included";
const SPACE_RECORD: &str = "a space-level record the member merely appears in";
const SOMEONE_ELSE: &str = "belongs to somebody else or to a conversation, so exporting it would hand over another person's data";

const KEPT_FOR_BLOCKERS: &str =
    "kept only for the members who blocked a deleted account, never the member's own data";

const NOT_A_MEMBER: &str =
    "an account that stands for somebody from a copied Discord server; nobody signs in to it";

const DECISIONS: &[(&str, &str, Fate)] = &[
    (
        "account_purges",
        "user_id",
        Fate::Excluded("a deletion still running, about an account that can no longer export"),
    ),
    (
        "module_data_purges",
        "user_id",
        Fate::Excluded("a purge still running, about an account that can no longer export"),
    ),
    ("access_tokens", "user_id", Fate::Excluded(CREDENTIAL)),
    ("voice_call_choices", "user_id", Fate::Excluded(DERIVED)),
    ("admin_audit_log", "actor_id", Fate::Excluded(STAFF_RECORD)),
    ("app_surfaces", "created_by", Fate::Excluded(BOT_CONFIG)),
    ("module_timers", "armed_by", Fate::Excluded(DERIVED)),
    (
        "blocked_author_canvas_comments",
        "author_id",
        Fate::Excluded(KEPT_FOR_BLOCKERS),
    ),
    (
        "new_account_freed",
        "user_id",
        Fate::Excluded("when the new account limits ended for the member; nothing they wrote"),
    ),
    (
        "blocked_author_canvas_objects",
        "author_id",
        Fate::Excluded(KEPT_FOR_BLOCKERS),
    ),
    (
        "blocked_author_messages",
        "author_id",
        Fate::Excluded(KEPT_FOR_BLOCKERS),
    ),
    (
        "attachment_uploaders",
        "uploaded_by",
        Fate::Exported("attachments.jsonl"),
    ),
    (
        "attachments",
        "original_uploaded_by",
        Fate::Excluded(
            "which upload's original was kept; the uploads themselves export through attachment_uploaders",
        ),
    ),
    (
        "bot_command_registrations",
        "bot_user_id",
        Fate::Excluded(BOT_CONFIG),
    ),
    ("bot_commands", "bot_user_id", Fate::Excluded(BOT_CONFIG)),
    ("bot_tokens", "bot_user_id", Fate::Excluded(BOT_CONFIG)),
    ("discord_bot_rights", "user_id", Fate::Excluded(BOT_CONFIG)),
    ("bot_tokens", "created_by", Fate::Excluded(BOT_CONFIG)),
    ("bot_ui_entries", "bot_user_id", Fate::Excluded(BOT_CONFIG)),
    ("call_records", "caller_id", Fate::Excluded(DERIVED)),
    (
        "trial_accounts",
        "user_id",
        Fate::Excluded("the account's own trial marker, not content"),
    ),
    (
        "call_transcript_lines",
        "speaker_id",
        Fate::Exported("transcript_lines.jsonl"),
    ),
    (
        "call_transcript_marks",
        "author_id",
        Fate::Exported("transcript_marks.jsonl"),
    ),
    (
        "call_transcripts",
        "started_by",
        Fate::Excluded("who asked for a transcript is a fact about the call, which others share"),
    ),
    ("canvas_comment_mentions", "user_id", Fate::Excluded(CANVAS)),
    ("canvas_comments", "author_id", Fate::Excluded(CANVAS)),
    ("canvas_audit_log", "actor_id", Fate::Excluded(CANVAS)),
    ("canvas_media_slots", "user_id", Fate::Excluded(CANVAS)),
    ("canvas_object_locks", "locked_by", Fate::Excluded(CANVAS)),
    ("canvas_objects", "author_id", Fate::Excluded(CANVAS)),
    ("canvas_ops", "actor_id", Fate::Excluded(CANVAS)),
    ("canvas_ops", "clear_author_id", Fate::Excluded(CANVAS)),
    ("canvas_tile_scenes", "ran_by", Fate::Excluded(CANVAS)),
    ("category_mutes", "user_id", Fate::Exported("settings.json")),
    ("web_app_saves", "user_id", Fate::Exported("settings.json")),
    ("web_app_store", "user_id", Fate::Exported("settings.json")),
    (
        "channel_notification_prefs",
        "user_id",
        Fate::Exported("settings.json"),
    ),
    ("channels", "room_owner_id", Fate::Excluded(SPACE_RECORD)),
    ("code_runs", "ran_by", Fate::Excluded(BOT_CONFIG)),
    ("custom_emoji", "uploader_id", Fate::Excluded(SPACE_RECORD)),
    ("custom_emoji", "bot_id", Fate::Excluded(BOT_CONFIG)),
    (
        "soundboard_clips",
        "uploader_id",
        Fate::Excluded(SPACE_RECORD),
    ),
    (
        "screen_stamps",
        "sender_id",
        Fate::Excluded("lives at most a day"),
    ),
    (
        "screen_stamps",
        "target_id",
        Fate::Excluded("lives at most a day"),
    ),
    ("space_lists", "user_id", Fate::Exported("space_list.json")),
    ("space_themes", "author_id", Fate::Excluded(SPACE_RECORD)),
    (
        "data_exports",
        "user_id",
        Fate::Excluded("the export jobs themselves, not content"),
    ),
    (
        "debug_logs",
        "user_id",
        Fate::Excluded("a diagnostic log sent to the admins and swept after 30 days, not content"),
    ),
    ("devices", "user_id", Fate::Excluded(CREDENTIAL)),
    ("dm_channels", "user_a", Fate::Excluded(SOMEONE_ELSE)),
    ("dm_channels", "user_b", Fate::Excluded(SOMEONE_ELSE)),
    ("dm_hides", "user_id", Fate::Excluded(SOMEONE_ELSE)),
    ("group_dm_members", "user_id", Fate::Excluded(SOMEONE_ELSE)),
    ("group_dm_members", "added_by", Fate::Excluded(SOMEONE_ELSE)),
    (
        "installed_modules",
        "bot_user_id",
        Fate::Excluded(BOT_CONFIG),
    ),
    ("interactions", "bot_id", Fate::Excluded(DERIVED)),
    ("interactions", "clicker_id", Fate::Excluded(DERIVED)),
    ("invite_redemptions", "user_id", Fate::Excluded(DERIVED)),
    ("invites", "created_by", Fate::Excluded(STAFF_RECORD)),
    (
        "link_handoffs",
        "user_id",
        Fate::Excluded("a short-lived sign-in handshake, a credential"),
    ),
    (
        "link_states",
        "user_id",
        Fate::Excluded("a short-lived sign-in handshake, a credential"),
    ),
    (
        "linked_accounts",
        "user_id",
        Fate::Exported("linked_accounts.jsonl"),
    ),
    ("login_throttle", "user_id", Fate::Excluded(CREDENTIAL)),
    ("member_nicknames", "set_by", Fate::Excluded(STAFF_RECORD)),
    (
        "member_nicknames",
        "user_id",
        Fate::Exported("profile.json"),
    ),
    ("member_roles", "user_id", Fate::Exported("profile.json")),
    ("member_timeouts", "issued_by", Fate::Excluded(STAFF_RECORD)),
    ("member_timeouts", "user_id", Fate::Excluded(STAFF_RECORD)),
    (
        "message_forwards",
        "origin_author_id",
        Fate::Excluded(SOMEONE_ELSE),
    ),
    ("message_command_causes", "user_id", Fate::Excluded(DERIVED)),
    ("message_mentions", "user_id", Fate::Excluded(DERIVED)),
    ("message_ops", "actor_id", Fate::Excluded(STAFF_RECORD)),
    (
        "message_repost_authors",
        "author_id",
        Fate::Excluded(SOMEONE_ELSE),
    ),
    ("messages", "author_id", Fate::Exported("messages.jsonl")),
    (
        "moderation_audit_log",
        "actor_id",
        Fate::Excluded(STAFF_RECORD),
    ),
    (
        "moderation_audit_log",
        "subject_id",
        Fate::Excluded(STAFF_RECORD),
    ),
    (
        "notification_schedule_allowed_channels",
        "user_id",
        Fate::Exported("settings.json"),
    ),
    (
        "notification_schedule_allowed_users",
        "allowed_user_id",
        Fate::Excluded("somebody else's allow list that names the member"),
    ),
    (
        "notification_schedule_allowed_users",
        "user_id",
        Fate::Exported("settings.json"),
    ),
    (
        "notification_schedule_days",
        "user_id",
        Fate::Exported("settings.json"),
    ),
    (
        "notification_schedules",
        "user_id",
        Fate::Exported("settings.json"),
    ),
    (
        "password_reset_codes",
        "issued_by",
        Fate::Excluded(CREDENTIAL),
    ),
    (
        "password_reset_codes",
        "user_id",
        Fate::Excluded(CREDENTIAL),
    ),
    ("host_owner_reset", "user_id", Fate::Excluded(CREDENTIAL)),
    ("join_addresses", "user_id", Fate::Excluded(CREDENTIAL)),
    ("join_codes", "user_id", Fate::Excluded(CREDENTIAL)),
    (
        "join_dropped_links",
        "user_id",
        Fate::Excluded("what a waiting account no longer has linked, kept for 30 days for a ban"),
    ),
    ("join_mails", "user_id", Fate::Excluded(CREDENTIAL)),
    ("join_marks", "user_id", Fate::Excluded(CREDENTIAL)),
    (
        "join_people",
        "user_id",
        Fate::Excluded("which copied person let them in; their linked accounts are exported"),
    ),
    ("pending_members", "user_id", Fate::Excluded(DERIVED)),
    ("pinned_messages", "pinned_by", Fate::Excluded(SPACE_RECORD)),
    (
        "poll_rankings",
        "user_id",
        Fate::Exported("poll_votes.jsonl"),
    ),
    ("poll_votes", "user_id", Fate::Exported("poll_votes.jsonl")),
    ("polls", "created_by", Fate::Excluded(BOT_CONFIG)),
    ("portal_proofs", "user_id", Fate::Excluded(CREDENTIAL)),
    (
        "push_outbox",
        "mass_authority_user_id",
        Fate::Excluded(DERIVED),
    ),
    ("reactions", "user_id", Fate::Exported("reactions.jsonl")),
    ("read_states", "user_id", Fate::Excluded(DERIVED)),
    ("reports", "reporter_id", Fate::Excluded(STAFF_RECORD)),
    ("reports", "resolved_by", Fate::Excluded(STAFF_RECORD)),
    (
        "reports",
        "snapshot_author_id",
        Fate::Excluded(STAFF_RECORD),
    ),
    ("roles", "managed_bot_id", Fate::Excluded(BOT_CONFIG)),
    ("saved_messages", "user_id", Fate::Exported("saved.jsonl")),
    (
        "user_favorites",
        "user_id",
        Fate::Exported("favorites.jsonl"),
    ),
    ("sessions", "user_id", Fate::Excluded(CREDENTIAL)),
    ("discord_commands", "bot_id", Fate::Excluded(BOT_CONFIG)),
    ("voice_silences", "set_by", Fate::Excluded(STAFF_RECORD)),
    ("voice_silences", "user_id", Fate::Excluded(STAFF_RECORD)),
    ("space_removals", "removed_by", Fate::Excluded(STAFF_RECORD)),
    ("space_removals", "user_id", Fate::Excluded(STAFF_RECORD)),
    (
        "space_settings",
        "welcome_author_id",
        Fate::Excluded(SPACE_RECORD),
    ),
    (
        "space_settings",
        "setup_claimed_by",
        Fate::Excluded(SPACE_RECORD),
    ),
    ("space_settings", "owner_id", Fate::Excluded(SPACE_RECORD)),
    ("private_threads", "made_by", Fate::Excluded(DERIVED)),
    ("thread_members", "user_id", Fate::Excluded(DERIVED)),
    ("totp_challenges", "user_id", Fate::Excluded(CREDENTIAL)),
    ("totp_recovery_codes", "user_id", Fate::Excluded(CREDENTIAL)),
    (
        "user_blocks",
        "blocked_id",
        Fate::Excluded("who blocked the member is the blocker's data, not theirs"),
    ),
    ("user_blocks", "blocker_id", Fate::Exported("blocks.jsonl")),
    ("user_notes", "author_id", Fate::Exported("notes.jsonl")),
    (
        "user_notes",
        "subject_id",
        Fate::Excluded("a note somebody else wrote about the member, theirs to keep"),
    ),
    ("user_totp_factors", "user_id", Fate::Excluded(CREDENTIAL)),
    (
        "username_collision_renames",
        "user_id",
        Fate::Excluded(CREDENTIAL),
    ),
    ("users", "id", Fate::Exported("profile.json")),
    (
        "voice_call_events",
        "user_id",
        Fate::Exported("call_events.jsonl"),
    ),
    (
        "voice_notify_prefs",
        "user_id",
        Fate::Exported("settings.json"),
    ),
    (
        "voice_sessions",
        "user_id",
        Fate::Exported("call_times.jsonl"),
    ),
    ("watch_sessions", "bot_user_id", Fate::Excluded(BOT_CONFIG)),
    (
        "watch_sessions",
        "controller_user_id",
        Fate::Excluded(BOT_CONFIG),
    ),
    (
        "discord_imports",
        "owner_id",
        Fate::Excluded("Discord's number of that server's owner, not an account here"),
    ),
    (
        "discord_imports",
        "started_by",
        Fate::Excluded(STAFF_RECORD),
    ),
    (
        "discord_links",
        "bot_id",
        Fate::Excluded("Discord's number of the link's own bot, not an account here"),
    ),
    (
        "discord_links",
        "owner_id",
        Fate::Excluded("Discord's number of that server's owner, not an account here"),
    ),
    ("discord_links", "started_by", Fate::Excluded(STAFF_RECORD)),
    (
        "discord_link_reactors",
        "user_id",
        Fate::Excluded("which of their reactions, exported already, were made on Discord"),
    ),
    (
        "discord_claim_codes",
        "issued_by",
        Fate::Excluded(CREDENTIAL),
    ),
    (
        "imported_claim_requests",
        "member_id",
        Fate::Excluded("a question to the administrators, gone once the answer was seen"),
    ),
    (
        "imported_claim_requests",
        "imported_id",
        Fate::Excluded("the copied account that was asked for, not the member"),
    ),
    (
        "discord_vouched",
        "user_id",
        Fate::Excluded("which copied account became theirs; its messages export as their own"),
    ),
    (
        "discord_thread_members",
        "user_id",
        Fate::Excluded("what the last copy found on Discord, kept to compare with the next one"),
    ),
    (
        "ban_covered_people",
        "user_id",
        Fate::Excluded("written only as a banned account is deleted, so it never exports"),
    ),
    (
        "discord_members",
        "user_id",
        Fate::Excluded("that they got their roles of the copied server; the roles show on them"),
    ),
    (
        "discord_removals",
        "started_by",
        Fate::Excluded(STAFF_RECORD),
    ),
    ("imported_people", "user_id", Fate::Excluded(NOT_A_MEMBER)),
    (
        "imported_people_claims",
        "imported_id",
        Fate::Excluded(NOT_A_MEMBER),
    ),
    (
        "imported_people_claims",
        "user_id",
        Fate::Excluded("which copied account became theirs; its messages export as their own"),
    ),
    ("retired_webhooks", "user_id", Fate::Excluded(BOT_CONFIG)),
    ("webhooks", "created_by", Fate::Excluded(BOT_CONFIG)),
    ("webhooks", "token_issued_by", Fate::Excluded(BOT_CONFIG)),
    ("webhooks", "user_id", Fate::Excluded(BOT_CONFIG)),
    ("ws_tickets", "user_id", Fate::Excluded(CREDENTIAL)),
];

async fn user_references() -> Vec<(String, String)> {
    crate::user_columns::user_columns("slimm-export-coverage").await
}

#[tokio::test]
async fn every_user_reference_is_exported_or_excluded_on_purpose() {
    let found = user_references().await;
    let undecided: Vec<_> = found
        .iter()
        .filter(|(t, c)| !DECISIONS.iter().any(|(dt, dc, _)| dt == t && dc == c))
        .collect();
    assert!(
        undecided.is_empty(),
        "these columns point at a user and a member's export neither carries \
         nor excludes them on purpose: {undecided:?}\nAdd an entry to DECISIONS."
    );
    let stale: Vec<_> = DECISIONS
        .iter()
        .filter(|(t, c, _)| !found.iter().any(|(ft, fc)| ft == t && fc == c))
        .map(|(t, c, _)| format!("{t}.{c}"))
        .collect();
    assert!(
        stale.is_empty(),
        "decisions about columns that are gone: {stale:?}"
    );
}

#[tokio::test]
async fn every_exported_file_is_really_in_the_archive() {
    let (store, _guard) = support::new_store("slimm-export-coverage-files").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let archive = w.archive(&alice, "member").await;

    let missing: Vec<_> = DECISIONS
        .iter()
        .filter_map(|(t, c, fate)| match fate {
            Fate::Exported(file) if !archive.entries.contains_key(*file) => {
                Some(format!("{t}.{c} -> {file}"))
            }
            _ => None,
        })
        .collect();

    assert!(
        missing.is_empty(),
        "named files the archive does not hold: {missing:?}"
    );
}

#[test]
fn every_exclusion_gives_a_reason() {
    for (table, column, fate) in DECISIONS {
        if let Fate::Excluded(reason) = fate {
            assert!(reason.len() > 12, "{table}.{column} has no real reason");
        }
    }
}
