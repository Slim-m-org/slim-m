// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What becomes of each column that points at a user, for the tests one level up.

/// What happens to a user-referencing column when that user's account goes.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) enum OnDelete {
    /// The row is removed: it is the person's own data and nobody else's.
    Purge,
    /// The row stays and the id is nulled: it is content other people can
    /// still see, and removing it would take their conversation with it.
    Anonymize,
    /// The row stays untouched, for a reason that has to be written down.
    Keep(&'static str),
    /// Nothing to do here: a cascade from a table that *is* purged already
    /// takes it, so naming it again would be dead code.
    CascadesFrom(&'static str),
}

const BLOCKER_OWNS: &str =
    "the blocker's own choice, which keeps hiding what the deleted account left behind";
const NOBODYS_ACCOUNT: &str =
    "the account of a deleted webhook, never a person's; its messages keep its number";
const KEPT_FOR_BLOCKERS: &str = "written by the deletion itself, only while a member still \
     blocks the account, and dropped with the last block";

const STAMP_ROW: &str =
    "swept 24 h after it is made; a reported row stays while its report is open";

/// The decision for every column in the schema that references `users`.
///
/// Adding a table with a user reference and not adding it here fails the
/// test below. That is the whole point: the failure is the prompt to decide,
/// and the entry is the record that somebody did.
pub(super) const DECISIONS: &[(&str, &str, OnDelete)] = &[
    ("account_purges", "user_id", OnDelete::Purge),
    ("host_owner_reset", "user_id", OnDelete::Purge),
    ("web_app_saves", "user_id", OnDelete::Purge),
    ("voice_call_choices", "user_id", OnDelete::Purge),
    ("web_app_store", "user_id", OnDelete::Purge),
    (
        "module_data_purges",
        "user_id",
        OnDelete::Keep("pending until the modules' data is purged, then dropped by the sweep"),
    ),
    (
        "access_tokens",
        "user_id",
        OnDelete::CascadesFrom("devices"),
    ),
    ("app_surfaces", "created_by", OnDelete::Anonymize),
    ("module_timers", "armed_by", OnDelete::Anonymize),
    (
        "blocked_author_canvas_comments",
        "author_id",
        OnDelete::Keep(KEPT_FOR_BLOCKERS),
    ),
    (
        "blocked_author_canvas_objects",
        "author_id",
        OnDelete::Keep(KEPT_FOR_BLOCKERS),
    ),
    (
        "blocked_author_messages",
        "author_id",
        OnDelete::Keep(KEPT_FOR_BLOCKERS),
    ),
    (
        "message_repost_authors",
        "author_id",
        OnDelete::Keep(
            "an id with no profile, so a blocker's block keeps covering a bot's re-post of the account",
        ),
    ),
    ("attachments", "original_uploaded_by", OnDelete::Anonymize),
    ("attachment_uploaders", "uploaded_by", OnDelete::Purge),
    ("bot_command_registrations", "bot_user_id", OnDelete::Purge),
    ("bot_commands", "bot_user_id", OnDelete::Purge),
    ("bot_ui_entries", "bot_user_id", OnDelete::Purge),
    ("bot_tokens", "bot_user_id", OnDelete::Purge),
    ("discord_bot_rights", "user_id", OnDelete::Purge),
    ("bot_tokens", "created_by", OnDelete::Anonymize),
    ("call_records", "caller_id", OnDelete::Anonymize),
    ("call_transcript_lines", "speaker_id", OnDelete::Purge),
    ("call_transcript_marks", "author_id", OnDelete::Purge),
    ("call_transcripts", "started_by", OnDelete::Anonymize),
    ("canvas_audit_log", "actor_id", OnDelete::Anonymize),
    ("canvas_comment_mentions", "user_id", OnDelete::Purge),
    ("canvas_comments", "author_id", OnDelete::Anonymize),
    ("canvas_media_slots", "user_id", OnDelete::Purge),
    ("canvas_object_locks", "locked_by", OnDelete::Anonymize),
    ("canvas_objects", "author_id", OnDelete::Anonymize),
    ("canvas_ops", "actor_id", OnDelete::Anonymize),
    (
        "canvas_ops",
        "clear_author_id",
        OnDelete::Keep(
            "the scope of a past clear, swept with the op log; nulling it would \
             turn a clear of one person's strokes into a clear of the whole canvas \
             on replay, and the id names only the tombstone",
        ),
    ),
    ("canvas_tile_scenes", "ran_by", OnDelete::Anonymize),
    ("code_runs", "ran_by", OnDelete::Anonymize),
    ("category_mutes", "user_id", OnDelete::Purge),
    ("channel_notification_prefs", "user_id", OnDelete::Purge),
    ("channels", "room_owner_id", OnDelete::Anonymize),
    ("thread_members", "user_id", OnDelete::Purge),
    ("private_threads", "made_by", OnDelete::Anonymize),
    ("custom_emoji", "uploader_id", OnDelete::Anonymize),
    ("custom_emoji", "bot_id", OnDelete::Purge),
    ("soundboard_clips", "uploader_id", OnDelete::Anonymize),
    ("screen_stamps", "sender_id", OnDelete::Keep(STAMP_ROW)),
    ("screen_stamps", "target_id", OnDelete::Keep(STAMP_ROW)),
    ("data_exports", "user_id", OnDelete::Purge),
    ("debug_logs", "user_id", OnDelete::Purge),
    ("space_themes", "author_id", OnDelete::Anonymize),
    ("devices", "user_id", OnDelete::Purge),
    ("trial_accounts", "user_id", OnDelete::Purge),
    (
        "dm_channels",
        "user_a",
        OnDelete::Keep(
            "deleting the row drops the DM channel and cascades its messages, \
             destroying the other participant's own history - the opposite of \
             anonymizing content that stays visible",
        ),
    ),
    (
        "dm_channels",
        "user_b",
        OnDelete::Keep("the other half of the same pair; see user_a"),
    ),
    ("admin_audit_log", "actor_id", OnDelete::Anonymize),
    ("dm_hides", "user_id", OnDelete::Purge),
    ("group_dm_members", "user_id", OnDelete::Purge),
    ("group_dm_members", "added_by", OnDelete::Anonymize),
    ("interactions", "bot_id", OnDelete::Purge),
    ("interactions", "clicker_id", OnDelete::Purge),
    ("invite_redemptions", "user_id", OnDelete::Purge),
    (
        "installed_modules",
        "bot_user_id",
        OnDelete::Keep(
            "a module's own principal, not a person; scheduled runs skip a deleted principal, and its past posts stay attributed",
        ),
    ),
    ("invites", "created_by", OnDelete::Anonymize),
    ("member_roles", "user_id", OnDelete::Purge),
    ("member_nicknames", "set_by", OnDelete::Anonymize),
    ("member_nicknames", "user_id", OnDelete::Purge),
    ("member_timeouts", "issued_by", OnDelete::Anonymize),
    (
        "member_timeouts",
        "user_id",
        OnDelete::Keep(
            "a timeout lapses by arithmetic at read time and its subject is \
             gone; the row is moderation history about the deployment rather \
             than the person's own data",
        ),
    ),
    ("join_addresses", "user_id", OnDelete::Purge),
    ("join_codes", "user_id", OnDelete::Purge),
    ("join_dropped_links", "user_id", OnDelete::Purge),
    ("join_mails", "user_id", OnDelete::Anonymize),
    ("join_marks", "user_id", OnDelete::Purge),
    ("join_people", "user_id", OnDelete::Purge),
    ("pending_members", "user_id", OnDelete::Purge),
    ("link_handoffs", "user_id", OnDelete::Purge),
    ("link_states", "user_id", OnDelete::Purge),
    ("linked_accounts", "user_id", OnDelete::Purge),
    ("message_forwards", "origin_author_id", OnDelete::Anonymize),
    ("message_command_causes", "user_id", OnDelete::Purge),
    ("message_mentions", "user_id", OnDelete::Purge),
    ("message_ops", "actor_id", OnDelete::Anonymize),
    ("messages", "author_id", OnDelete::Anonymize),
    ("moderation_audit_log", "actor_id", OnDelete::Anonymize),
    (
        "moderation_audit_log",
        "subject_id",
        OnDelete::Keep("an audit log of what was done, kept for accountability"),
    ),
    (
        "notification_schedule_allowed_channels",
        "user_id",
        OnDelete::Purge,
    ),
    (
        "notification_schedule_allowed_users",
        "user_id",
        OnDelete::Purge,
    ),
    (
        "notification_schedule_allowed_users",
        "allowed_user_id",
        OnDelete::Purge,
    ),
    (
        "notification_schedule_days",
        "user_id",
        OnDelete::CascadesFrom("notification_schedules"),
    ),
    ("new_account_freed", "user_id", OnDelete::Purge),
    ("notification_schedules", "user_id", OnDelete::Purge),
    ("password_reset_codes", "issued_by", OnDelete::Anonymize),
    ("password_reset_codes", "user_id", OnDelete::Purge),
    ("pinned_messages", "pinned_by", OnDelete::Anonymize),
    (
        "poll_rankings",
        "user_id",
        OnDelete::CascadesFrom("poll_votes"),
    ),
    ("poll_votes", "user_id", OnDelete::Purge),
    ("polls", "created_by", OnDelete::Anonymize),
    ("portal_proofs", "user_id", OnDelete::Purge),
    (
        "push_outbox",
        "mass_authority_user_id",
        OnDelete::Keep(
            "a row lives ten minutes at most, and nobody is pushed for a closed account",
        ),
    ),
    ("reactions", "user_id", OnDelete::Purge),
    ("read_states", "user_id", OnDelete::Purge),
    ("reports", "reporter_id", OnDelete::Anonymize),
    ("reports", "resolved_by", OnDelete::Anonymize),
    ("reports", "snapshot_author_id", OnDelete::Anonymize),
    ("login_throttle", "user_id", OnDelete::Purge),
    ("roles", "managed_bot_id", OnDelete::Anonymize),
    ("saved_messages", "user_id", OnDelete::Purge),
    ("sessions", "user_id", OnDelete::CascadesFrom("devices")),
    ("discord_commands", "bot_id", OnDelete::Purge),
    ("voice_silences", "set_by", OnDelete::Anonymize),
    ("voice_silences", "user_id", OnDelete::Purge),
    ("space_removals", "removed_by", OnDelete::Anonymize),
    (
        "space_removals",
        "user_id",
        OnDelete::Keep("the removal is about them and outlives the account"),
    ),
    (
        "space_settings",
        "welcome_author_id",
        OnDelete::Keep("the system welcome principal, never a person's account"),
    ),
    (
        "space_settings",
        "setup_claimed_by",
        OnDelete::Keep(
            "only decides who is offered the one-time setup; a tombstoned id \
             names nobody and matches no signed-in admin",
        ),
    ),
    (
        "space_settings",
        "owner_id",
        OnDelete::Keep(
            "the Space's, not the person's: ownership passes on to the next \
             owner in the same transaction (store::space_owner::hand_on_owner)",
        ),
    ),
    ("totp_challenges", "user_id", OnDelete::Purge),
    ("totp_recovery_codes", "user_id", OnDelete::Purge),
    ("user_blocks", "blocked_id", OnDelete::Keep(BLOCKER_OWNS)),
    ("user_blocks", "blocker_id", OnDelete::Purge),
    ("user_totp_factors", "user_id", OnDelete::Purge),
    ("username_collision_renames", "user_id", OnDelete::Purge),
    ("space_lists", "user_id", OnDelete::Purge),
    ("user_favorites", "user_id", OnDelete::Purge),
    ("user_notes", "author_id", OnDelete::Purge),
    (
        "user_notes",
        "subject_id",
        OnDelete::Keep("somebody else's note about them, and theirs to keep"),
    ),
    ("users", "id", OnDelete::Keep("the tombstone itself")),
    ("voice_call_events", "user_id", OnDelete::Purge),
    ("voice_sessions", "user_id", OnDelete::Purge),
    ("voice_notify_prefs", "user_id", OnDelete::Purge),
    ("watch_sessions", "bot_user_id", OnDelete::Purge),
    ("watch_sessions", "controller_user_id", OnDelete::Anonymize),
    (
        "discord_imports",
        "owner_id",
        OnDelete::Keep("Discord's number of that server's owner, not an account here"),
    ),
    ("discord_imports", "started_by", OnDelete::Anonymize),
    (
        "discord_links",
        "bot_id",
        OnDelete::Keep("Discord's number of the link's own bot, not an account here"),
    ),
    (
        "discord_links",
        "owner_id",
        OnDelete::Keep("Discord's number of that server's owner, not an account here"),
    ),
    ("discord_links", "started_by", OnDelete::Anonymize),
    ("discord_link_reactors", "user_id", OnDelete::Purge),
    ("discord_claim_codes", "issued_by", OnDelete::Purge),
    ("imported_claim_requests", "member_id", OnDelete::Purge),
    ("imported_claim_requests", "imported_id", OnDelete::Purge),
    ("discord_members", "user_id", OnDelete::Purge),
    (
        "ban_covered_people",
        "user_id",
        OnDelete::Keep("whom a ban covers, which stands until somebody lifts it"),
    ),
    ("discord_vouched", "user_id", OnDelete::Purge),
    ("discord_thread_members", "user_id", OnDelete::Purge),
    ("discord_removals", "started_by", OnDelete::Anonymize),
    ("imported_people", "user_id", OnDelete::Purge),
    (
        "imported_people_claims",
        "imported_id",
        OnDelete::CascadesFrom("imported_people_claims.user_id"),
    ),
    ("imported_people_claims", "user_id", OnDelete::Purge),
    (
        "retired_webhooks",
        "user_id",
        OnDelete::Keep(NOBODYS_ACCOUNT),
    ),
    ("webhooks", "created_by", OnDelete::Anonymize),
    ("webhooks", "token_issued_by", OnDelete::Anonymize),
    ("webhooks", "user_id", OnDelete::Purge),
    ("ws_tickets", "user_id", OnDelete::CascadesFrom("devices")),
];
