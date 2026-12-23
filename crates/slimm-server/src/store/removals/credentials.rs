// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a removal revokes beside the sessions and invites of the member: the credentials they
//! were shown, and those made with one of them. See decision 0028.

use std::collections::BTreeMap;

use sqlx::SqliteConnection;

use super::RemoveMemberError;
use crate::ids::{SessionId, UserId};
use crate::store::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use crate::store::sessions::revoke_session_rows;

/// The member who goes, and whose act it is.
#[derive(Clone, Copy)]
pub(super) struct Holder {
    pub(super) user_id: UserId,
    pub(super) removed_by: UserId,
    pub(super) now: i64,
}

/// Revokes the live bot tokens the member was shown when minting or reissuing them, what every
/// bot made while they held a token of it, live or not, and the webhooks whose current URL they
/// were shown. Returns the sessions behind the tokens. The bots stay, for an administrator to
/// re-key.
///
/// A host-run connector's token never left the host, and a bot's own token is
/// left to the bot rule in [`Store::restore_to_space`](crate::store::Store::restore_to_space).
pub(super) async fn revoke_shown_to(
    tx: &mut SqliteConnection,
    holder: Holder,
) -> Result<Vec<SessionId>, RemoveMemberError> {
    let tokens = sqlx::query!(
        r#"SELECT session_id AS "session_id!: SessionId", bot_user_id AS "bot!: UserId",
                  revoked_at IS NULL AS "is_live!: bool"
           FROM bot_tokens
           WHERE created_by = ?1 AND bot_user_id != ?1
             AND NOT EXISTS (
               SELECT 1 FROM installed_modules m
               JOIN connector_host_runs h ON h.module_id = m.id
               WHERE m.bot_user_id = bot_tokens.bot_user_id
             )"#,
        holder.user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    let mut bots = BTreeMap::new();
    let mut sessions = Vec::new();
    for token in tokens {
        *bots.entry(token.bot).or_insert(false) |= token.is_live;
        if token.is_live {
            sqlx::query!(
                "UPDATE bot_tokens SET revoked_at = ? WHERE session_id = ?",
                holder.now,
                token.session_id
            )
            .execute(&mut *tx)
            .await?;
            revoke_session_rows(tx, token.session_id, holder.now).await?;
            sessions.push(token.session_id);
        }
    }
    for (bot, loses_token) in bots {
        revoke_made_by_bot(tx, holder, bot, loses_token).await?;
    }
    let reason = "its URL was held by a removed member";
    let theirs: Vec<UserId> = sqlx::query_scalar!(
        r#"DELETE FROM webhooks WHERE token_issued_by = ? RETURNING user_id AS "user_id!: UserId""#,
        holder.user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    record_webhooks(tx, holder, &theirs, reason).await?;
    Ok(sessions)
}

/// Revokes the invites a bot made and the webhook URLs it was shown, except those from while a
/// token of it was live that somebody else was shown and none of this member's. So a time no
/// row accounts for counts as the member's, because the row of a replaced token may be gone.
async fn revoke_made_by_bot(
    tx: &mut SqliteConnection,
    holder: Holder,
    bot: UserId,
    loses_token: bool,
) -> Result<(), RemoveMemberError> {
    let invites = sqlx::query!(
        "UPDATE invites SET revoked_at = ?3
         WHERE created_by = ?1 AND revoked_at IS NULL AND (
           EXISTS (SELECT 1 FROM bot_tokens t WHERE t.bot_user_id = ?1 AND t.created_by = ?2
                   AND invites.created_at BETWEEN t.created_at AND COALESCE(t.revoked_at, ?3))
           OR NOT EXISTS (SELECT 1 FROM bot_tokens t WHERE t.bot_user_id = ?1
                   AND invites.created_at BETWEEN t.created_at AND COALESCE(t.revoked_at, ?3)))",
        bot,
        holder.user_id,
        holder.now
    )
    .execute(&mut *tx)
    .await?
    .rows_affected();
    let webhooks: Vec<UserId> = sqlx::query_scalar!(
        r#"DELETE FROM webhooks WHERE token_issued_by = ?1 AND (
             EXISTS (SELECT 1 FROM bot_tokens t WHERE t.bot_user_id = ?1 AND t.created_by = ?2
                     AND token_issued_at BETWEEN t.created_at AND COALESCE(t.revoked_at, ?3))
             OR NOT EXISTS (SELECT 1 FROM bot_tokens t WHERE t.bot_user_id = ?1
                     AND token_issued_at BETWEEN t.created_at AND COALESCE(t.revoked_at, ?3)))
           RETURNING user_id AS "user_id!: UserId""#,
        bot,
        holder.user_id,
        holder.now
    )
    .fetch_all(&mut *tx)
    .await?;
    let reason = "its URL was held by a bot of a removed member";
    record_webhooks(tx, holder, &webhooks, reason).await?;
    let webhooks = webhooks.len();
    if !loses_token {
        // The log has no word for this: `bot_revoke` would say that the bot lost its token.
        tracing::info!(%bot, invites, webhooks, "revoked what a bot made under an earlier token");
        return Ok(());
    }
    let reason = format!(
        "its token was held by a removed member; invites revoked: {invites}, webhooks: {webhooks}"
    );
    let act = (bot, ModerationAction::BotRevoke);
    record(tx, holder, act, &reason).await
}

/// Records each revoked webhook as the remover's act, as an administrator's revoke does.
async fn record_webhooks(
    tx: &mut SqliteConnection,
    holder: Holder,
    principals: &[UserId],
    reason: &str,
) -> Result<(), RemoveMemberError> {
    for principal in principals {
        let act = (*principal, ModerationAction::WebhookRevoke);
        record(tx, holder, act, reason).await?;
    }
    Ok(())
}

async fn record(
    tx: &mut SqliteConnection,
    holder: Holder,
    (subject_id, action): (UserId, ModerationAction),
    reason: &str,
) -> Result<(), RemoveMemberError> {
    let entry = ModerationAudit {
        actor_id: holder.removed_by,
        subject_id,
        action,
        reason: Some(reason),
        until: None,
        created_at: holder.now,
    };
    Ok(record_moderation_audit(tx, entry).await?)
}
