// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `moderation_audit_log`: one row per removal, restore, timeout and lift,
//! written in the same transaction as the state change it records.
//!
//! `space_removals` and `member_timeouts` hold one row per member and answer
//! only "is this in force right now" - a restore deletes the removal it
//! reverses, and a re-issued timeout overwrites the one it replaces. This
//! table is where the acts themselves accumulate, so that neither of those
//! tables has to grow a soft-delete every in-force query would then have to
//! learn to skip. See the migration's own comment for that reasoning.
//!
//! `/reports/history` (`store/moderation_history.rs`) reads it over HTTP,
//! merged with resolved reports into one feed.

use super::{Channel, NEUTRAL_ROOM_NAME, Store, now_ms};
use crate::ids::{ChannelId, MessageId, UserId};

/// Every act the audit log records. The table's own CHECK no longer lists
/// them (migration 0118), so this enum is the one place a new act is added:
/// no table rebuild, and no free-text action can reach the log.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ModerationAction {
    Remove,
    Kick,
    Restore,
    Timeout,
    TimeoutCleared,
    MessagesDeleted,
    BotCreate,
    BotRevoke,
    BotPermissionGrant,
    BotTokenReissue,
    WebhookCreate,
    WebhookRevoke,
    WebhookRotate,
    TotpCleared,
    AccountDelete,
    ResetCodeIssue,
    NicknameSet,
    NicknameClear,
    VoiceMove,
    VoiceKick,
    VoiceSilence,
    OwnerHandoff,
    OwnerTimeoutEnded,
    MessagePinChanged,
    MessagePreviewRemoved,
    WebhookRename,
    DiscordClaimCodeIssue,
    DiscordClaim,
    BotItemsRevoked,
    ClaimRequestAccept,
    ClaimRequestDecline,
    JoinAccept,
    JoinDecline,
    VoiceAccessLost,
    HostResetCode,
    HostSecondStepOff,
}

impl ModerationAction {
    #[cfg(test)]
    pub(crate) const ALL: [Self; 36] = [
        Self::Remove,
        Self::Kick,
        Self::Restore,
        Self::Timeout,
        Self::TimeoutCleared,
        Self::MessagesDeleted,
        Self::BotCreate,
        Self::BotRevoke,
        Self::BotPermissionGrant,
        Self::BotTokenReissue,
        Self::WebhookCreate,
        Self::WebhookRevoke,
        Self::WebhookRotate,
        Self::TotpCleared,
        Self::AccountDelete,
        Self::ResetCodeIssue,
        Self::NicknameSet,
        Self::NicknameClear,
        Self::VoiceMove,
        Self::VoiceKick,
        Self::VoiceSilence,
        Self::OwnerHandoff,
        Self::OwnerTimeoutEnded,
        Self::MessagePinChanged,
        Self::MessagePreviewRemoved,
        Self::WebhookRename,
        Self::DiscordClaimCodeIssue,
        Self::DiscordClaim,
        Self::BotItemsRevoked,
        Self::ClaimRequestAccept,
        Self::ClaimRequestDecline,
        Self::JoinAccept,
        Self::JoinDecline,
        Self::VoiceAccessLost,
        Self::HostResetCode,
        Self::HostSecondStepOff,
    ];

    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Remove => "remove",
            Self::Kick => "kick",
            Self::Restore => "restore",
            Self::Timeout => "timeout",
            Self::TimeoutCleared => "timeout_cleared",
            Self::MessagesDeleted => "messages_deleted",
            Self::BotCreate => "bot_create",
            Self::BotRevoke => "bot_revoke",
            Self::BotPermissionGrant => "bot_permission_grant",
            Self::BotTokenReissue => "bot_token_reissue",
            Self::WebhookCreate => "webhook_create",
            Self::WebhookRevoke => "webhook_revoke",
            Self::WebhookRotate => "webhook_rotate",
            Self::TotpCleared => "totp_cleared",
            Self::AccountDelete => "account_delete",
            Self::ResetCodeIssue => "reset_code_issue",
            Self::NicknameSet => "nickname_set",
            Self::NicknameClear => "nickname_clear",
            Self::VoiceMove => "voice_move",
            Self::VoiceKick => "voice_kick",
            Self::VoiceSilence => "voice_silence",
            Self::OwnerHandoff => "owner_handoff",
            Self::OwnerTimeoutEnded => "owner_timeout_ended",
            Self::MessagePinChanged => "message_pin_changed",
            Self::MessagePreviewRemoved => "message_preview_removed",
            Self::WebhookRename => "webhook_rename",
            Self::DiscordClaimCodeIssue => "discord_claim_code_issue",
            Self::DiscordClaim => "discord_claim",
            Self::BotItemsRevoked => "bot_items_revoked",
            Self::ClaimRequestAccept => "claim_request_accept",
            Self::ClaimRequestDecline => "claim_request_decline",
            Self::JoinAccept => "join_accept",
            Self::JoinDecline => "join_decline",
            Self::VoiceAccessLost => "voice_access_lost",
            Self::HostResetCode => "host_reset_code",
            Self::HostSecondStepOff => "host_second_step_off",
        }
    }
}

/// One moderation act, as it is written down.
///
/// `until` is the deadline the act concerns: the new one for a `timeout`, the
/// one cut short for a `timeout_cleared`, and absent for a removal or restore.
pub(super) struct ModerationAudit<'a> {
    pub(super) actor_id: UserId,
    pub(super) subject_id: UserId,
    pub(super) action: ModerationAction,
    pub(super) reason: Option<&'a str>,
    pub(super) until: Option<i64>,
    pub(super) created_at: i64,
}

/// Where an act on messages happened. Only the Discord-shaped log shows it, to who sees the channel.
#[derive(Clone, Copy, Default)]
pub(super) struct Whereabouts {
    pub(super) channel_id: Option<ChannelId>,
    pub(super) message_id: Option<MessageId>,
    /// How many messages of the subject it was about.
    pub(super) amount: Option<i64>,
}

/// Appends one audit row.
///
/// Takes a connection rather than the transaction itself so a caller can pass
/// `&mut *tx` and have the audit commit or roll back with the act it records;
/// a moderation change that lands without its trail, or a trail without its
/// change, is worse than either failing.
pub(super) async fn record_moderation_audit(
    conn: &mut sqlx::SqliteConnection,
    entry: ModerationAudit<'_>,
) -> Result<(), sqlx::Error> {
    record_moderation_audit_at(conn, entry, Whereabouts::default()).await
}

/// [`record_moderation_audit`] for an act on somebody's messages.
pub(super) async fn record_moderation_audit_at(
    conn: &mut sqlx::SqliteConnection,
    entry: ModerationAudit<'_>,
    at: Whereabouts,
) -> Result<(), sqlx::Error> {
    let action = entry.action.as_str();
    sqlx::query!(
        r#"INSERT INTO moderation_audit_log
               (actor_id, subject_id, action, reason, until, created_at,
                channel_id, message_id, amount)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"#,
        entry.actor_id,
        entry.subject_id,
        action,
        entry.reason,
        entry.until,
        entry.created_at,
        at.channel_id,
        at.message_id,
        at.amount
    )
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// Appends one row for an act the server took on its own, such as passing ownership on: no member
/// did it, so its actor is null, the system actor of decision 0092, and it has no reason or deadline.
pub(super) async fn record_system_moderation_audit(
    conn: &mut sqlx::SqliteConnection,
    subject_id: UserId,
    action: ModerationAction,
    created_at: i64,
) -> Result<(), sqlx::Error> {
    let action = action.as_str();
    sqlx::query!(
        "INSERT INTO moderation_audit_log (subject_id, action, created_at) VALUES (?, ?, ?)",
        subject_id,
        action,
        created_at
    )
    .execute(&mut *conn)
    .await?;
    Ok(())
}

impl Store {
    /// What a call line keeps of its channel: the id, for each reader to be shown the name they may
    /// see. A temporary room is named after its owner and the log outlives the account, so its
    /// lobby stands for it, or the neutral name once that is gone.
    pub(crate) async fn logged_place(&self, channel: &Channel) -> anyhow::Result<String> {
        if !channel.room.is_room() {
            return Ok(channel.id.0.to_string());
        }
        let lobby = match channel.room.lobby_id {
            Some(id) => self.channel(id).await?,
            None => None,
        };
        Ok(lobby.map_or_else(|| NEUTRAL_ROOM_NAME.to_owned(), |c| c.id.0.to_string()))
    }

    /// Writes down that `actor` disconnected `subject` from a call; `place` is [`Self::logged_place`] of it.
    pub async fn record_voice_kick(
        &self,
        actor: UserId,
        subject: UserId,
        place: Option<&str>,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        record_moderation_audit(
            &mut tx,
            ModerationAudit {
                actor_id: actor,
                subject_id: subject,
                action: ModerationAction::VoiceKick,
                reason: place,
                until: None,
                created_at: now_ms(),
            },
        )
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Writes down that a change of permissions ended `subject`'s place on the call in
    /// `channel_id`; `true` if it did. Nothing for what has a line of its own (a removal, a
    /// timeout), for a channel that is gone or a direct message, or twice within a minute.
    pub async fn record_voice_access_lost(
        &self,
        subject: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<bool> {
        let action = ModerationAction::VoiceAccessLost.as_str();
        let now = now_ms();
        let place = match self.channel(channel_id).await? {
            Some(channel) => self.logged_place(&channel).await?,
            None => return Ok(false),
        };
        let written = sqlx::query!(
            "INSERT INTO moderation_audit_log (subject_id, action, reason, created_at)
             SELECT u.id, ?3, ?5, ?4 FROM users u JOIN channels c ON c.id = ?2
              WHERE u.id = ?1 AND u.deleted_at IS NULL
                AND c.deleted_at IS NULL AND c.kind != 'dm'
                AND NOT EXISTS (SELECT 1 FROM space_removals WHERE user_id = ?1)
                AND NOT EXISTS (SELECT 1 FROM member_timeouts WHERE user_id = ?1 AND until > ?4)
                AND NOT EXISTS (SELECT 1 FROM moderation_audit_log
                                 WHERE subject_id = ?1 AND action = ?3 AND created_at > ?4 - 60000)",
            subject,
            channel_id,
            action,
            now,
            place
        )
        .execute(&self.writer)
        .await?;
        Ok(written.rows_affected() > 0)
    }

    /// Writes down that `actor` moved `subject` between two calls; `route` is "<from id> to <to id>".
    pub async fn record_voice_move(
        &self,
        actor: UserId,
        subject: UserId,
        route: &str,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        record_moderation_audit(
            &mut tx,
            ModerationAudit {
                actor_id: actor,
                subject_id: subject,
                action: ModerationAction::VoiceMove,
                reason: Some(route),
                until: None,
                created_at: now_ms(),
            },
        )
        .await?;
        tx.commit().await?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::ModerationAction;

    /// The schema documents the action enum clients switch on; a variant
    /// added here without it would reach clients undocumented.
    /// `ALL` is hand-kept; this ties it to the enum. A new variant forces an
    /// arm here (the match has no wildcard), and its index then has to be in
    /// `ALL` for the length check to pass.
    #[test]
    fn all_lists_every_variant_once() {
        fn position(action: ModerationAction) -> usize {
            match action {
                ModerationAction::Remove => 0,
                ModerationAction::Restore => 1,
                ModerationAction::Timeout => 2,
                ModerationAction::TimeoutCleared => 3,
                ModerationAction::MessagesDeleted => 4,
                ModerationAction::BotCreate => 5,
                ModerationAction::BotRevoke => 6,
                ModerationAction::BotPermissionGrant => 7,
                ModerationAction::WebhookCreate => 8,
                ModerationAction::WebhookRevoke => 9,
                ModerationAction::WebhookRotate => 10,
                ModerationAction::TotpCleared => 11,
                ModerationAction::AccountDelete => 12,
                ModerationAction::ResetCodeIssue => 13,
                ModerationAction::NicknameSet => 14,
                ModerationAction::NicknameClear => 15,
                ModerationAction::VoiceMove => 16,
                ModerationAction::BotTokenReissue => 17,
                ModerationAction::OwnerHandoff => 18,
                ModerationAction::OwnerTimeoutEnded => 19,
                ModerationAction::MessagePinChanged => 20,
                ModerationAction::MessagePreviewRemoved => 21,
                ModerationAction::WebhookRename => 22,
                ModerationAction::VoiceKick => 23,
                ModerationAction::Kick => 24,
                ModerationAction::VoiceSilence => 25,
                ModerationAction::DiscordClaimCodeIssue => 26,
                ModerationAction::DiscordClaim => 27,
                ModerationAction::BotItemsRevoked => 28,
                ModerationAction::ClaimRequestAccept => 29,
                ModerationAction::ClaimRequestDecline => 30,
                ModerationAction::JoinAccept => 31,
                ModerationAction::JoinDecline => 32,
                ModerationAction::VoiceAccessLost => 33,
                ModerationAction::HostResetCode => 34,
                ModerationAction::HostSecondStepOff => 35,
            }
        }
        let mut seen = vec![false; ModerationAction::ALL.len()];
        for action in ModerationAction::ALL {
            seen[position(action)] = true;
        }
        assert!(seen.iter().all(|s| *s), "ALL is missing a variant");
    }

    #[test]
    fn every_action_is_in_the_schema_and_nothing_else_is() {
        let text = std::fs::read_to_string(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../schema/openapi.yaml"
        ))
        .unwrap();
        let schema: serde_json::Value = serde_saphyr::from_str_with_options(
            &text,
            serde_saphyr::options! { strict_booleans: true },
        )
        .unwrap();
        let documented: Vec<&str> =
            schema["components"]["schemas"]["AuditLogHistoryEntry"]["properties"]["action"]["enum"]
                .as_array()
                .expect("AuditLogHistoryEntry.action enum")
                .iter()
                .map(|v| v.as_str().unwrap())
                .collect();
        let mut ours: Vec<&str> = ModerationAction::ALL.iter().map(|a| a.as_str()).collect();
        let mut theirs = documented.clone();
        ours.sort_unstable();
        theirs.sort_unstable();
        assert_eq!(ours, theirs);
    }
}
