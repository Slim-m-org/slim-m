// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a removal revokes beside the sessions and invites of the member: the credentials they
//! were shown, and those made with one of them. See decision 0028.

use sqlx::SqliteConnection;

use super::RemoveMemberError;
use super::held::Held;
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

/// Revokes the live bot tokens the member was shown when minting or reissuing them, what each
/// bot made while a token of it was live that they were shown, and the webhooks whose current
/// URL they were shown. Returns the sessions behind the tokens. The bots stay, for an
/// administrator to re-key.
///
/// A bot's own token is left to the bot rule in
/// [`Store::restore_to_space`](crate::store::Store::restore_to_space).
pub(super) async fn revoke_shown_to(
    tx: &mut SqliteConnection,
    holder: Holder,
) -> Result<Vec<SessionId>, RemoveMemberError> {
    let bots = sqlx::query_scalar!(
        r#"SELECT DISTINCT bot_user_id AS "bot!: UserId" FROM bot_tokens
           WHERE created_by = ?1 AND bot_user_id != ?1"#,
        holder.user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    let mut sessions = Vec::new();
    for bot in bots {
        sessions.extend(revoke_of_bot(tx, holder, bot).await?);
    }
    let shown = sqlx::query_scalar!(
        r#"DELETE FROM webhooks WHERE token_issued_by = ? RETURNING user_id AS "user_id!: UserId""#,
        holder.user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    let reason = "its URL was held by a removed member";
    record_webhooks(tx, holder, &shown, reason).await?;
    Ok(sessions)
}

/// Revokes what the member held of one bot; returns the sessions of the tokens it lost.
async fn revoke_of_bot(
    tx: &mut SqliteConnection,
    holder: Holder,
    bot: UserId,
) -> Result<Vec<SessionId>, RemoveMemberError> {
    let tokens = sqlx::query!(
        r#"SELECT session_id AS "session_id!: SessionId", created_by AS "created_by: UserId",
                  created_at, revoked_at,
                  revoked_at IS NULL AND EXISTS (
                    SELECT 1 FROM installed_modules m
                    JOIN connector_host_runs h ON h.module_id = m.id
                    WHERE m.bot_user_id = bot_tokens.bot_user_id
                  ) AS "never_left_the_host!: bool"
           FROM bot_tokens WHERE bot_user_id = ?"#,
        bot
    )
    .fetch_all(&mut *tx)
    .await?;
    let mut held = Held::default();
    let mut lost = Vec::new();
    for token in tokens {
        let is_theirs = token.created_by == Some(holder.user_id) && !token.never_left_the_host;
        held.add(is_theirs, token.created_at, token.revoked_at);
        if is_theirs && token.revoked_at.is_none() {
            lost.push(token.session_id);
        }
    }
    if !held.is_any_theirs() {
        return Ok(lost);
    }
    for &session in &lost {
        sqlx::query!(
            "UPDATE bot_tokens SET revoked_at = ? WHERE session_id = ?",
            holder.now,
            session
        )
        .execute(&mut *tx)
        .await?;
        revoke_session_rows(tx, session, holder.now).await?;
    }
    let made = revoke_made_by_bot(tx, holder, bot, &held.merged()).await?;
    let action = match lost.is_empty() {
        false => ModerationAction::BotRevoke,
        true if made == (0, 0) => return Ok(lost),
        true => ModerationAction::BotItemsRevoked,
    };
    let (invites, webhooks) = made;
    let reason = format!(
        "its token was held by a removed member; invites revoked: {invites}, webhooks: {webhooks}"
    );
    record(tx, holder, (bot, action), &reason).await?;
    Ok(lost)
}

/// Revokes the invites a bot made and the webhook URLs it was shown while the member held a
/// token of it, and says how many of each.
async fn revoke_made_by_bot(
    tx: &mut SqliteConnection,
    holder: Holder,
    bot: UserId,
    held: &Held,
) -> Result<(usize, usize), RemoveMemberError> {
    let invites = sqlx::query!(
        "SELECT code, created_at FROM invites WHERE created_by = ? AND revoked_at IS NULL",
        bot
    )
    .fetch_all(&mut *tx)
    .await?;
    let mut revoked = 0;
    for invite in invites.iter().filter(|invite| held.at(invite.created_at)) {
        sqlx::query!(
            "UPDATE invites SET revoked_at = ? WHERE code = ?",
            holder.now,
            invite.code
        )
        .execute(&mut *tx)
        .await?;
        revoked += 1;
    }
    let webhooks = sqlx::query!(
        r#"SELECT user_id AS "user_id!: UserId", token_issued_at FROM webhooks
           WHERE token_issued_by = ?"#,
        bot
    )
    .fetch_all(&mut *tx)
    .await?;
    let shown = webhooks.iter().filter(|hook| held.at(hook.token_issued_at));
    let shown: Vec<UserId> = shown.map(|hook| hook.user_id).collect();
    for hook in &shown {
        sqlx::query!("DELETE FROM webhooks WHERE user_id = ?", hook)
            .execute(&mut *tx)
            .await?;
    }
    let reason = "its URL was held by a bot of a removed member";
    record_webhooks(tx, holder, &shown, reason).await?;
    Ok((revoked, shown.len()))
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
