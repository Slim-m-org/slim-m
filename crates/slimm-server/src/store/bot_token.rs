// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Re-issuing a bot's token: an administrator's answer to a lost credential.
//! See `docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md`.

use crate::auth::{generate_secret, hash_secret};
use crate::ids::{DeviceId, SessionId, UserId};
use crate::permissions::Permissions;
use crate::store::Turn;

use super::bots::{BOT_TOKEN_PREFIX, Bot};
use super::discord::rights::{DiscordRights, kept_discord_rights};
use super::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use super::removals::must_be_here;
use super::sessions::revoke_session_rows;
use super::{Store, now_ms};

/// A bot's fresh token, the only time it is legible, and the sessions the old
/// one held. The caller must publish `Event::SessionRevoked` for each.
pub struct ReissuedToken {
    pub bot: Bot,
    pub token: String,
    pub revoked: Vec<SessionId>,
}

pub enum ReissueError {
    NoSuchBot,
    /// A removed bot gets its token back with the member, not before.
    Removed,
    /// It has a right beside its role that the caller does not hold: its token would hand it over.
    NotCovered,
    /// The swap committed but reading the bot back failed; the sessions it revoked still need announcing.
    ReadBack {
        revoked: Vec<SessionId>,
        error: anyhow::Error,
    },
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for ReissueError {
    fn from(err: sqlx::Error) -> Self {
        Self::Internal(err.into())
    }
}

impl From<anyhow::Error> for ReissueError {
    fn from(err: anyhow::Error) -> Self {
        Self::Internal(err)
    }
}

impl Store {
    /// Revokes whatever token the bot holds and mints a new one, in one
    /// transaction so a failure leaves the old token live. The account, its
    /// role and everything it authored are kept.
    pub async fn reissue_bot_token(
        &self,
        bot_id: UserId,
        (reissued_by, held): (UserId, Permissions),
    ) -> Result<ReissuedToken, ReissueError> {
        let turn = self.turn().await?;
        self.reissue_bot_token_in(turn, bot_id, (reissued_by, held))
            .await
    }

    /// [`Self::reissue_bot_token`] in a turn the caller judged under.
    pub async fn reissue_bot_token_in(
        &self,
        Turn { mut tx, .. }: Turn,
        bot_id: UserId,
        (reissued_by, held): (UserId, Permissions),
    ) -> Result<ReissuedToken, ReissueError> {
        let now = now_ms();
        let account = sqlx::query!(
            r#"SELECT display_name,
                      EXISTS (SELECT 1 FROM space_removals WHERE user_id = users.id)
                          AS "removed!: bool"
               FROM users WHERE id = ? AND is_bot = 1 AND deleted_at IS NULL"#,
            bot_id
        )
        .fetch_optional(&mut *tx)
        .await?
        .ok_or(ReissueError::NoSuchBot)?;
        if account.removed {
            return Err(ReissueError::Removed);
        }
        let kept = kept_discord_rights(&mut tx, bot_id).await?;
        if !kept.may_be_given(DiscordRights::default(), held) {
            return Err(ReissueError::NotCovered);
        }

        let revoked = revoke_bot_tokens(&mut tx, bot_id, now).await?;
        let token =
            mint_bot_token(&mut tx, bot_id, &account.display_name, reissued_by, now).await?;
        record_moderation_audit(
            &mut tx,
            ModerationAudit {
                actor_id: reissued_by,
                subject_id: bot_id,
                action: ModerationAction::BotTokenReissue,
                reason: None,
                until: None,
                created_at: now,
            },
        )
        .await?;
        tx.commit().await?;

        let listed = match self.list_bots(true).await {
            Ok(listed) => listed,
            Err(error) => return Err(ReissueError::ReadBack { revoked, error }),
        };
        let Some(bot) = listed.into_iter().find(|b| b.user_id == bot_id) else {
            return Err(ReissueError::ReadBack {
                revoked,
                error: anyhow::anyhow!("a reissued bot is missing from the list"),
            });
        };
        Ok(ReissuedToken {
            bot,
            token,
            revoked,
        })
    }
}

/// Revokes every live token `bot_id` holds and their sessions; the sessions, for `Event::SessionRevoked`.
pub(in crate::store) async fn revoke_bot_tokens(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    bot_id: UserId,
    now: i64,
) -> anyhow::Result<Vec<SessionId>> {
    let old = sqlx::query!(
        r#"SELECT session_id AS "session_id!: SessionId"
           FROM bot_tokens WHERE bot_user_id = ? AND revoked_at IS NULL"#,
        bot_id
    )
    .fetch_all(&mut **tx)
    .await?;
    sqlx::query!(
        "UPDATE bot_tokens SET revoked_at = ? WHERE bot_user_id = ? AND revoked_at IS NULL",
        now,
        bot_id
    )
    .execute(&mut **tx)
    .await?;
    let mut revoked = Vec::with_capacity(old.len());
    for row in old {
        revoke_session_rows(tx, row.session_id, now).await?;
        revoked.push(row.session_id);
    }
    Ok(revoked)
}

/// Mints a token on a fresh device and session for `bot_id`; the plaintext, legible this once.
pub(in crate::store) async fn mint_bot_token(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    bot_id: UserId,
    name: &str,
    created_by: UserId,
    now: i64,
) -> anyhow::Result<String> {
    // A connector's container is given its token in the connector's own name.
    if created_by != bot_id {
        must_be_here(&mut *tx, created_by).await?;
    }
    let token = format!("{BOT_TOKEN_PREFIX}{}", generate_secret());
    let token_hash = hash_secret(&token);
    let (device_id, session_id) = (DeviceId::generate(), SessionId::generate());
    sqlx::query!(
        "INSERT INTO devices (id, user_id, name, created_at) VALUES (?, ?, ?, ?)",
        device_id,
        bot_id,
        name,
        now
    )
    .execute(&mut **tx)
    .await?;
    sqlx::query!(
        "INSERT INTO sessions (id, user_id, device_id, created_at) VALUES (?, ?, ?, ?)",
        session_id,
        bot_id,
        device_id,
        now
    )
    .execute(&mut **tx)
    .await?;
    sqlx::query!(
        "INSERT INTO bot_tokens
           (token_hash, bot_user_id, session_id, name, created_by, created_at)
         VALUES (?, ?, ?, ?, ?, ?)",
        token_hash,
        bot_id,
        session_id,
        name,
        created_by,
        now
    )
    .execute(&mut **tx)
    .await?;
    Ok(token)
}
