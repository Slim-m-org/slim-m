// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The queries behind a member's data export: only rows the member wrote or
//! owns. Every one is keyed on `?1`, the member, and none selects another
//! person's message text; `docs/data-export-format.md` lists the result.

use super::Store;
use super::export_rows::RowStream;
use super::export_scope::{live_channel, parent_joins};
use super::reaction_keys::{emoji_by_id, shown_key};
use crate::ids::UserId;

const PROFILE: &str = "SELECT id, username, display_name, pronouns, about, status_text,
        profile_color_rgb,
        CASE profile_ring WHEN 0 THEN 'false' ELSE 'true' END AS profile_ring_json,
        CASE WHEN call_tile_picture_chosen = 1 AND call_tile_picture_updated_at IS NOT NULL
                  AND COALESCE(call_tile, 'banner') = 'banner' THEN 'picture'
             ELSE COALESCE(call_tile, 'banner') END AS call_tile,
        call_tile_rgb, created_at, avatar_updated_at, banner_updated_at, call_tile_picture_updated_at,
        (SELECT nickname FROM member_nicknames WHERE user_id = ?1) AS nickname,
        (SELECT json_group_array(json_object('id', lower(hex(r.id)), 'name', r.name))
           FROM member_roles mr JOIN roles r ON r.id = mr.role_id
          WHERE mr.user_id = ?1 AND r.is_everyone = 0) AS roles_json
     FROM users WHERE id = ?1";

const SETTINGS: &str = "SELECT presence_visibility, notification_preference,
        push_include_content AS has_push_content,
        (SELECT json_group_array(json_object('channel_id', lower(hex(channel_id)),
                'preference', preference, 'updated_at', updated_at))
           FROM channel_notification_prefs WHERE user_id = ?1) AS channel_preferences_json,
        (SELECT json_group_array(json_object('channel_id', lower(hex(channel_id)),
                'joins', joins, 'streams', json(CASE streams WHEN 1 THEN 'true' ELSE 'false' END), 'updated_at', updated_at))
           FROM voice_notify_prefs WHERE user_id = ?1) AS voice_notifications_json,
        (SELECT json_group_array(json_object('category_id', lower(hex(category_id)),
                'created_at', created_at))
           FROM category_mutes WHERE user_id = ?1) AS category_mutes_json,
        (SELECT json_group_array(json_object('module_id', module_id,
                'value', json(value), 'updated_at', updated_at))
           FROM web_app_saves WHERE user_id = ?1) AS web_app_saves_json,
        (SELECT json_group_array(json_object('module_id', module_id,
                'shared', json(iif(shared, 'true', 'false')), 'key', key,
                'value', json(value), 'updated_at', updated_at))
           FROM web_app_store WHERE user_id = ?1) AS web_app_store_json,
        (SELECT json_object('timezone', s.timezone, 'off_hours_mode', s.off_hours_mode,
                'snooze_until', s.snooze_until,
                'days', (SELECT json_group_array(json_object('weekday', weekday,
                        'start_minute', start_minute, 'end_minute', end_minute))
                   FROM notification_schedule_days WHERE user_id = ?1),
                'allowed_user_ids', (SELECT json_group_array(lower(hex(allowed_user_id)))
                   FROM notification_schedule_allowed_users WHERE user_id = ?1),
                'allowed_channel_ids', (SELECT json_group_array(lower(hex(allowed_channel_id)))
                   FROM notification_schedule_allowed_channels WHERE user_id = ?1))
           FROM notification_schedules s WHERE s.user_id = ?1) AS notification_schedule_json
     FROM users WHERE id = ?1";

const LINKED: &str = "SELECT provider, external_id, username, display_name, workspace, linked_at,
        CASE share_activity WHEN 1 THEN 'true' ELSE 'false' END AS share_activity_json
     FROM linked_accounts WHERE user_id = ?1 ORDER BY provider";

// A thread under a direct message reports the direct message's kind and no name.
const MESSAGES: &str = concat!(
    "SELECT m.id, m.channel_id, COALESCE(tpc.kind, c.kind) AS channel_kind,
        CASE WHEN COALESCE(tpc.kind, c.kind) = 'dm' THEN NULL ELSE c.name END AS channel_name,
        c.parent_message_id AS thread_of_message_id,
        m.seq, m.content, m.is_encrypted, m.created_at, m.edited_at, m.reply_to_id,
        (SELECT json_group_array(json_patch(json_object('sha256', lower(hex(ma.sha256)),
                'filename', COALESCE(ma.filename, a.filename), 'content_type', a.content_type,
                'size', a.size,
                'spoiler', json(CASE ma.spoiler WHEN 1 THEN 'true' ELSE 'false' END),
                'included', json(CASE WHEN EXISTS (SELECT 1 FROM attachment_uploaders au
                        WHERE au.sha256 = ma.sha256 AND au.uploaded_by = ?1)
                    THEN 'true' ELSE 'false' END)),
                json_object('width', v.width, 'height', v.height)))
           FROM message_attachments ma JOIN attachments a ON a.sha256 = ma.sha256
           LEFT JOIN attachment_video_sizes v ON v.sha256 = ma.sha256
          WHERE ma.message_id = m.id) AS attachments_json,
        CASE WHEN f.message_id IS NULL THEN NULL ELSE json_object(
            'origin_message_id', lower(hex(f.origin_message_id)),
            'origin_channel_id', lower(hex(f.origin_channel_id)),
            'origin_created_at', f.origin_created_at) END AS forwarded_from_json
     FROM messages m
     JOIN channels c ON c.id = m.channel_id ",
    parent_joins!(),
    " LEFT JOIN message_forwards f ON f.message_id = m.id
     WHERE m.author_id = ?1 AND m.deleted_at IS NULL AND ",
    live_channel!(),
    " ORDER BY m.fts_rowid"
);

const MESSAGES_COUNT: &str = concat!(
    "SELECT COUNT(*) FROM messages m
     JOIN channels c ON c.id = m.channel_id ",
    parent_joins!(),
    " WHERE m.author_id = ?1 AND m.deleted_at IS NULL AND ",
    live_channel!()
);

const REACTIONS: &str = concat!(
    "SELECT r.message_id, m.channel_id, ",
    shown_key!(),
    " AS emoji, MIN(r.created_at) AS created_at
     FROM reactions r
     JOIN messages m ON m.id = r.message_id
     JOIN channels c ON c.id = m.channel_id ",
    emoji_by_id!(),
    parent_joins!(),
    " WHERE r.user_id = ?1 AND m.deleted_at IS NULL AND ",
    live_channel!(),
    " GROUP BY 1, 3 ORDER BY 1, 3"
);

// A saved message carries its text only when the member wrote it.
const SAVED: &str = concat!(
    "SELECT s.message_id, m.channel_id, s.saved_at,
        m.author_id = ?1 AS is_own,
        CASE WHEN m.author_id = ?1 THEN m.content END AS content
     FROM saved_messages s
     JOIN messages m ON m.id = s.message_id
     JOIN channels c ON c.id = m.channel_id ",
    parent_joins!(),
    " WHERE s.user_id = ?1 AND m.deleted_at IS NULL AND ",
    live_channel!(),
    " ORDER BY s.saved_at, s.message_id"
);

const FAVORITES: &str = "SELECT f.id, f.kind, f.title, f.created_at, f.gif_full_url AS gif_url,
        lower(hex(f.attachment_sha256)) AS attachment_id, f.message_id
     FROM user_favorites f WHERE f.user_id = ?1 ORDER BY f.position, f.id";

const NOTES: &str = "SELECT n.subject_id, u.username AS subject_username, n.body,
        n.created_at, n.updated_at
     FROM user_notes n JOIN users u ON u.id = n.subject_id
     WHERE n.author_id = ?1 ORDER BY n.subject_id";

// Not the sealed bytes: an archive goes to more places than the list may (decision 0174).
const SPACE_LIST: &str = "SELECT updated_at FROM space_lists WHERE user_id = ?1";

const BLOCKS: &str = "SELECT b.blocked_id, u.username AS blocked_username, b.created_at
     FROM user_blocks b JOIN users u ON u.id = b.blocked_id
     WHERE b.blocker_id = ?1 ORDER BY b.blocked_id";

const POLL_VOTES: &str = concat!(
    "SELECT v.message_id, p.channel_id, v.position, v.voted_at,
        (SELECT json_group_array(r.position) FROM
            (SELECT position FROM poll_rankings
              WHERE message_id = v.message_id AND user_id = v.user_id ORDER BY rank) r
        ) AS ranking_json
     FROM poll_votes v JOIN polls p ON p.message_id = v.message_id
     JOIN messages m ON m.id = v.message_id AND m.deleted_at IS NULL
     JOIN channels c ON c.id = p.channel_id ",
    parent_joins!(),
    " WHERE v.user_id = ?1 AND ",
    live_channel!(),
    " ORDER BY v.message_id"
);

const CALL_EVENTS: &str = concat!(
    "SELECT e.channel_id, e.at, e.kind FROM voice_call_events e
     JOIN channels c ON c.id = e.channel_id ",
    parent_joins!(),
    " WHERE e.user_id = ?1 AND ",
    live_channel!(),
    " ORDER BY e.at"
);

// Every time the member was in a call, from the table modules read.
const CALL_TIMES: &str = concat!(
    "SELECT s.channel_id, s.joined_at, s.left_at, s.alone_ms FROM voice_sessions s
     JOIN channels c ON c.id = s.channel_id ",
    parent_joins!(),
    " WHERE s.user_id = ?1 AND ",
    live_channel!(),
    " ORDER BY s.joined_at, s.id"
);

// What the member said on calls, with the call's channel, the line's times and its language.
const TRANSCRIPT_LINES: &str = concat!(
    "SELECT t.id AS transcript_id, t.channel_id, l.seq, l.at, l.end_at, l.language, l.text
     FROM call_transcript_lines l
     JOIN call_transcripts t ON t.id = l.transcript_id
     JOIN channels c ON c.id = t.channel_id ",
    parent_joins!(),
    " WHERE l.speaker_id = ?1 AND ",
    live_channel!(),
    " ORDER BY l.at, l.id"
);

// The marks and notes the member made on calls, with the call's channel.
const TRANSCRIPT_MARKS: &str = concat!(
    "SELECT m.id, t.id AS transcript_id, t.channel_id, m.at, m.line_seq, m.kind, m.text, m.source
     FROM call_transcript_marks m
     JOIN call_transcripts t ON t.id = m.transcript_id
     JOIN channels c ON c.id = t.channel_id ",
    parent_joins!(),
    " WHERE m.author_id = ?1 AND ",
    live_channel!(),
    " ORDER BY m.at, m.id"
);

// Files the member uploaded and still has on a live message of their own.
const ATTACHMENTS: &str = concat!(
    "SELECT lower(hex(a.sha256)) AS sha256, a.size, a.content_type,
        (SELECT filename FROM attachment_uploaders
          WHERE sha256 = a.sha256 AND uploaded_by = ?1) AS filename, a.full_size
     FROM attachments a
     WHERE EXISTS (SELECT 1 FROM attachment_uploaders au
                    WHERE au.sha256 = a.sha256 AND au.uploaded_by = ?1)
       AND EXISTS (SELECT 1 FROM message_attachments ma
                     JOIN messages m ON m.id = ma.message_id
                     JOIN channels c ON c.id = m.channel_id ",
    parent_joins!(),
    " WHERE ma.sha256 = a.sha256 AND m.author_id = ?1
                      AND m.deleted_at IS NULL AND ",
    live_channel!(),
    ")
     ORDER BY a.sha256"
);

const ATTACHMENTS_COUNT: &str = concat!(
    "SELECT COUNT(*) FROM attachments a
     WHERE EXISTS (SELECT 1 FROM attachment_uploaders au
                    WHERE au.sha256 = a.sha256 AND au.uploaded_by = ?1)
       AND EXISTS (SELECT 1 FROM message_attachments ma
                     JOIN messages m ON m.id = ma.message_id
                     JOIN channels c ON c.id = m.channel_id ",
    parent_joins!(),
    " WHERE ma.sha256 = a.sha256 AND m.author_id = ?1
                      AND m.deleted_at IS NULL AND ",
    live_channel!(),
    ")"
);

/// The member's export sets, each a stream so a large account stays small in memory.
impl Store {
    pub async fn export_member_profile(
        &self,
        user: UserId,
    ) -> anyhow::Result<Option<serde_json::Value>> {
        self.one_row(PROFILE, user.0).await
    }

    pub async fn export_member_settings(
        &self,
        user: UserId,
    ) -> anyhow::Result<Option<serde_json::Value>> {
        self.one_row(SETTINGS, user.0).await
    }

    pub async fn export_member_space_list(
        &self,
        user: UserId,
    ) -> anyhow::Result<Option<serde_json::Value>> {
        self.one_row(SPACE_LIST, user.0).await
    }

    pub fn export_member_linked_accounts(&self, user: UserId) -> RowStream {
        self.stream_rows(LINKED, user.0)
    }

    pub fn export_member_messages(&self, user: UserId) -> RowStream {
        self.stream_rows(MESSAGES, user.0)
    }

    pub fn export_member_reactions(&self, user: UserId) -> RowStream {
        self.stream_rows(REACTIONS, user.0)
    }

    pub fn export_member_saved(&self, user: UserId) -> RowStream {
        self.stream_rows(SAVED, user.0)
    }

    pub fn export_member_favorites(&self, user: UserId) -> RowStream {
        self.stream_rows(FAVORITES, user.0)
    }

    pub fn export_member_notes(&self, user: UserId) -> RowStream {
        self.stream_rows(NOTES, user.0)
    }

    pub fn export_member_blocks(&self, user: UserId) -> RowStream {
        self.stream_rows(BLOCKS, user.0)
    }

    pub fn export_member_poll_votes(&self, user: UserId) -> RowStream {
        self.stream_rows(POLL_VOTES, user.0)
    }

    pub fn export_member_call_events(&self, user: UserId) -> RowStream {
        self.stream_rows(CALL_EVENTS, user.0)
    }

    pub fn export_member_call_times(&self, user: UserId) -> RowStream {
        self.stream_rows(CALL_TIMES, user.0)
    }

    pub fn export_member_transcript_lines(&self, user: UserId) -> RowStream {
        self.stream_rows(TRANSCRIPT_LINES, user.0)
    }

    pub fn export_member_transcript_marks(&self, user: UserId) -> RowStream {
        self.stream_rows(TRANSCRIPT_MARKS, user.0)
    }

    pub fn export_member_attachments(&self, user: UserId) -> RowStream {
        self.stream_rows(ATTACHMENTS, user.0)
    }

    pub async fn export_member_counts(&self, user: UserId) -> anyhow::Result<(i64, i64)> {
        let messages = self.count_rows(MESSAGES_COUNT, user.0).await?;
        let files = self.count_rows(ATTACHMENTS_COUNT, user.0).await?;
        Ok((messages, files))
    }
}
