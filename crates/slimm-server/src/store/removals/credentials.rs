// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a removal revokes beside the sessions and invites of the member: the credentials they
//! were shown, and those made with one of them. See decision 0028.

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

/// Revokes the live bot tokens the member was shown when minting or reissuing them, with what
/// each bot made under that token, and the webhooks whose current URL they were shown. Returns
/// the sessions behind the tokens. The bots stay, for an administrator to re-key.
///
/// A host-run connector's token never left the host, and a bot's own token is
/// left to the bot rule in [`Store::restore_to_space`](crate::store::Store::restore_to_space).
pub(super) async fn revoke_shown_to(
    tx: &mut SqliteConnection,
    holder: Holder,
) -> Result<Vec<SessionId>, RemoveMemberError> {
    let tokens = sqlx::query!(
        r#"UPDATE bot_tokens SET revoked_at = ?1
           WHERE created_by = ?2 AND revoked_at IS NULL AND bot_user_id != ?2
             AND NOT EXISTS (
               SELECT 1 FROM installed_modules m
               JOIN connector_host_runs h ON h.module_id = m.id
               WHERE m.bot_user_id = bot_tokens.bot_user_id
             )
           RETURNING session_id AS "session_id!: SessionId", bot_user_id AS "bot!: UserId""#,
        holder.now,
        holder.user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    for token in &tokens {
        revoke_session_rows(tx, token.session_id, holder.now).await?;
        revoke_made_by_bot(tx, holder, token.bot).await?;
    }
    let reason = "its URL was held by a removed member";
    revoke_webhooks(tx, holder, (holder.user_id, 0), reason).await?;
    Ok(tokens.into_iter().map(|token| token.session_id).collect())
}

/// Since when the member may have held a token of `bot`: the first they were shown, or the end of
/// the last one shown to somebody else, whichever is earlier. Without such a one it is the bot's
/// creation, because the row of a replaced token may be gone.
async fn held_since(
    tx: &mut SqliteConnection,
    holder: Holder,
    bot: UserId,
) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT MIN(
             (SELECT MIN(created_at) FROM bot_tokens WHERE bot_user_id = ?1 AND created_by = ?2),
             COALESCE(
               (SELECT MAX(revoked_at) FROM bot_tokens
                WHERE bot_user_id = ?1 AND created_by IS NOT ?2),
               (SELECT created_at FROM users WHERE id = ?1))
           ) AS "since!: i64""#,
        bot,
        holder.user_id
    )
    .fetch_one(tx)
    .await
}

/// Revokes the invites a bot made and the webhook URLs it was shown since this member held a
/// token of it. What it made before that stays. The log counts both.
async fn revoke_made_by_bot(
    tx: &mut SqliteConnection,
    holder: Holder,
    bot: UserId,
) -> Result<(), RemoveMemberError> {
    let since = held_since(&mut *tx, holder, bot).await?;
    let invites = sqlx::query!(
        "UPDATE invites SET revoked_at = ?
         WHERE created_by = ? AND revoked_at IS NULL AND created_at >= ?",
        holder.now,
        bot,
        since
    )
    .execute(&mut *tx)
    .await?
    .rows_affected();
    let reason = "its URL was held by a bot of a removed member";
    let webhooks = revoke_webhooks(tx, holder, (bot, since), reason).await?;
    let reason = format!(
        "its token was held by a removed member; invites revoked: {invites}, webhooks: {webhooks}"
    );
    let act = (bot, ModerationAction::BotRevoke);
    record(tx, holder, act, &reason).await
}

/// Revokes the webhooks whose current URL `shown_to` was shown since then, the way an
/// administrator's revoke does, recording each as the remover's act. Returns how many.
async fn revoke_webhooks(
    tx: &mut SqliteConnection,
    holder: Holder,
    (shown_to, since): (UserId, i64),
    reason: &str,
) -> Result<usize, RemoveMemberError> {
    let principals: Vec<UserId> = sqlx::query_scalar!(
        r#"DELETE FROM webhooks WHERE token_issued_by = ? AND token_issued_at >= ?
           RETURNING user_id AS "user_id!: UserId""#,
        shown_to,
        since
    )
    .fetch_all(&mut *tx)
    .await?;
    for principal in &principals {
        let act = (*principal, ModerationAction::WebhookRevoke);
        record(tx, holder, act, reason).await?;
    }
    Ok(principals.len())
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
