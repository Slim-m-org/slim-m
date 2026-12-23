// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Removing somebody from the Space, and letting them back in.
//!
//! There is no membership row to delete - one deployment is one community and
//! holding an account *is* membership - so a removal is a standing refusal
//! recorded against the account: live sessions are torn down, sign-in stops
//! working, and the member list stops listing them.
//!
//! What is deliberately left alone is everything they wrote. Removing a
//! person is not a reason to rewrite a conversation other people were part
//! of, so no authorship join learns about this table; anonymizing content is
//! [`Store::delete_account`]'s job and stays a separate, heavier act that the
//! account's own holder or an administrator chooses on purpose.

use sqlx::SqliteConnection;

use super::bot_emoji::drop_emoji_of_bot;
use super::discord::rights::{DiscordRights, keep_discord_rights};
use super::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use super::roles::administrator_count;
use super::sessions::revoke_session_rows;
use super::{Store, now_ms};
use crate::ids::{SessionId, UserId};

/// A removal in force, for the administration screen that reverses it.
#[derive(Debug, Clone)]
pub struct SpaceRemoval {
    pub user_id: UserId,
    pub username: String,
    pub display_name: String,
    pub reason: Option<String>,
    /// Null once the removing moderator's own account is deleted.
    pub removed_by: Option<UserId>,
    pub removed_at: i64,
    /// A kick: their next sign-in ends it. See [`Removal::may_return`].
    pub may_return: bool,
    /// The invite this member registered through, or `None` if they had
    /// none - a ban-evasion signal for whoever is reviewing this list; see
    /// MOD9. `/members/removed` already requires BAN_MEMBERS, so this is
    /// never gated further.
    pub invite_code: Option<String>,
}

/// How somebody is put out.
#[derive(Debug, Clone, Copy)]
pub struct Removal<'a> {
    pub by: UserId,
    pub reason: Option<&'a str>,
    /// A kick rather than a standing removal: they lose their sessions and
    /// their roles, and the next time they sign in they are a member again,
    /// unless new members are being kept out. A bot has no sign-in, so a
    /// kicked bot stays out until somebody lets it back in.
    pub may_return: bool,
}

/// Why a removal was refused.
#[derive(Debug)]
pub enum RemoveMemberError {
    /// The account does not exist or was deleted, or it was to be kicked and is already out.
    UserNotFound,
    /// Removing them would leave a deployment nobody can administer.
    LastAdministrator,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for RemoveMemberError {
    fn from(err: sqlx::Error) -> Self {
        RemoveMemberError::Internal(err.into())
    }
}

impl From<anyhow::Error> for RemoveMemberError {
    fn from(err: anyhow::Error) -> Self {
        RemoveMemberError::Internal(err)
    }
}

impl Store {
    /// Removes a member and tears down their live access, returning the
    /// sessions that were revoked so the caller can close those sockets: their
    /// own, and those behind the bot tokens they were shown.
    ///
    /// Write-first under `BEGIN IMMEDIATE`, so a sign-in racing this
    /// serializes against it the same way one racing an account deletion
    /// does: [`Store::open_session`]'s device insert is conditional on there
    /// being no removal row, and whichever of the two commits first wins.
    ///
    /// Idempotent on a member already removed - the row is replaced, which
    /// also re-revokes anything that somehow reappeared.
    ///
    /// Refuses to remove the last administrator, for the reason
    /// [`Store::delete_account`] gives: roles, invites and moderation all need
    /// a bit that no reachable account would hold afterwards.
    pub async fn remove_from_space(
        &self,
        user_id: UserId,
        removed_by: UserId,
        reason: Option<&str>,
    ) -> Result<Vec<SessionId>, RemoveMemberError> {
        let removal = Removal {
            by: removed_by,
            reason,
            may_return: false,
        };
        Ok(self
            .apply_removal(user_id, removal)
            .await?
            .unwrap_or_default())
    }

    /// [`Self::remove_from_space`], answering `None` when the same moderator
    /// had already removed them for the same reason: the client's replay of a
    /// removal whose reply was lost, which writes no audit row and moves nothing.
    pub async fn apply_removal(
        &self,
        user_id: UserId,
        removal: Removal<'_>,
    ) -> Result<Option<Vec<SessionId>>, RemoveMemberError> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let revoked = remove_one(&mut tx, user_id, removal, now).await?;
        tx.commit().await?;
        Ok(revoked)
    }

    /// Lets a removed member back in. `false` if they were not removed.
    ///
    /// A human's sessions stay revoked: readmission restores the right to
    /// sign in, not the credentials on whatever devices were signed in at the
    /// time. That reasoning is vacuous for a bot, which has no sign-in to
    /// retry - its token *is* its only credential, so leaving its session
    /// revoked would make restoring it a member-list fiction that still
    /// 401s on the next request. So a bot's session is the one exception: if
    /// it still backs a live (non-revoked) `bot_tokens` row, restoring
    /// un-revokes it too. A token an admin revoked before the removal stays
    /// dead, because that row's `revoked_at` is already set and the join
    /// below excludes it - restoring reverses the removal, not an earlier,
    /// unrelated revocation.
    ///
    /// Deleting the row is what lifts the removal, so the act itself is only
    /// recorded in `moderation_audit_log` - and only when there was something
    /// to lift, since restoring somebody who was never removed did nothing.
    pub async fn restore_to_space(
        &self,
        user_id: UserId,
        restored_by: UserId,
    ) -> anyhow::Result<bool> {
        Ok(self.lift_removal(user_id, restored_by).await?.is_some())
    }

    /// [`Self::restore_to_space`], answering whether what it lifted was a kick.
    pub async fn lift_removal(
        &self,
        user_id: UserId,
        restored_by: UserId,
    ) -> anyhow::Result<Option<bool>> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;

        let lifted = sqlx::query_scalar!(
            r#"DELETE FROM space_removals WHERE user_id = ? RETURNING may_return AS "kick!: bool""#,
            user_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        if lifted.is_some() {
            unrevoke_live_bot_session(&mut tx, user_id).await?;
            record_moderation_audit(
                &mut tx,
                ModerationAudit {
                    actor_id: restored_by,
                    subject_id: user_id,
                    action: ModerationAction::Restore,
                    reason: None,
                    until: None,
                    created_at: now,
                },
            )
            .await?;
        }

        tx.commit().await?;
        Ok(lifted)
    }

    /// Whether `user_id` is removed from the Space.
    pub async fn is_removed(&self, user_id: UserId) -> anyhow::Result<bool> {
        let mut conn = self.pool.acquire().await?;
        Ok(removed(&mut conn, user_id).await?)
    }

    /// Every removal in force, newest first, with enough identity to show a
    /// row for somebody the member list deliberately no longer carries.
    pub async fn list_removals(&self) -> anyhow::Result<Vec<SpaceRemoval>> {
        let rows = sqlx::query!(
            r#"SELECT r.user_id AS "user_id!: UserId", u.username, u.display_name,
                      r.reason, r.removed_by AS "removed_by?: UserId", r.removed_at,
                      r.may_return AS "may_return!: bool"
               FROM space_removals r
               JOIN users u ON u.id = r.user_id
               WHERE u.deleted_at IS NULL
               ORDER BY r.removed_at DESC"#
        )
        .fetch_all(&self.pool)
        .await?;
        let ids: Vec<UserId> = rows.iter().map(|r| r.user_id).collect();
        let invite_codes = self.registration_invite_codes(&ids).await?;
        Ok(rows
            .into_iter()
            .map(|r| SpaceRemoval {
                invite_code: invite_codes.get(&r.user_id).cloned(),
                user_id: r.user_id,
                username: r.username,
                display_name: r.display_name,
                reason: r.reason,
                removed_by: r.removed_by,
                removed_at: r.removed_at,
                may_return: r.may_return,
            })
            .collect())
    }
}

/// Ends a kick for somebody who is signing in; whether there was one. While
/// new members are being kept out, those who were kicked stay out as well.
pub(super) async fn end_kick(
    conn: &mut SqliteConnection,
    user_id: UserId,
) -> Result<bool, sqlx::Error> {
    let ended = sqlx::query!(
        "DELETE FROM space_removals WHERE user_id = ? AND may_return = 1
         AND NOT EXISTS (SELECT 1 FROM space_settings WHERE id = 1 AND joins_paused = 1)",
        user_id
    )
    .execute(&mut *conn)
    .await?;
    Ok(ended.rows_affected() > 0)
}

/// The removal check, on a connection, so the login path can run it inside
/// the transaction it already holds.
pub(super) async fn removed(
    conn: &mut SqliteConnection,
    user_id: UserId,
) -> Result<bool, sqlx::Error> {
    Ok(sqlx::query_scalar!(
        r#"SELECT 1 AS "one!: i64" FROM space_removals WHERE user_id = ?"#,
        user_id
    )
    .fetch_optional(&mut *conn)
    .await?
    .is_some())
}

/// The one who asks was put out, or turned off, while their request was under way.
#[derive(Debug)]
pub struct PutOut;

impl std::fmt::Display for PutOut {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("the account was removed in the meantime")
    }
}

impl std::error::Error for PutOut {}

/// Refuses to keep for `user_id` what their removal would have taken from them. Asked in the
/// write transaction that keeps it, since a request is signed in long before it writes.
pub(super) async fn must_be_here(
    conn: &mut SqliteConnection,
    user_id: UserId,
) -> anyhow::Result<()> {
    match removed(conn, user_id).await? {
        true => Err(PutOut.into()),
        false => Ok(()),
    }
}

/// [`must_be_here`] for what a bot also loses by being turned off or by leaving.
pub(super) async fn bot_must_be_here(
    conn: &mut SqliteConnection,
    bot: UserId,
) -> anyhow::Result<()> {
    must_be_here(&mut *conn, bot).await?;
    let is_on: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM bot_tokens WHERE bot_user_id = ? AND revoked_at IS NULL)",
    )
    .bind(bot)
    .fetch_one(conn)
    .await?;
    match is_on {
        true => Ok(()),
        false => Err(PutOut.into()),
    }
}

/// Un-revokes the session behind `user_id`'s live bot token, if it is a bot
/// and has one.
///
/// Scoped by joining on `bot_tokens.revoked_at IS NULL`, so this only ever
/// touches the one session an active bot token still points at - never a
/// human's session, and never a bot session whose token was independently
/// revoked before the removal it is now being lifted from. A no-op for a
/// human, and for a bot with no live token, since the `UPDATE` then matches
/// nothing.
async fn unrevoke_live_bot_session(
    tx: &mut SqliteConnection,
    user_id: UserId,
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "UPDATE sessions SET revoked_at = NULL
         WHERE revoked_at IS NOT NULL
           AND id IN (
             SELECT session_id FROM bot_tokens
             WHERE bot_user_id = ? AND revoked_at IS NULL
           )",
        user_id
    )
    .execute(&mut *tx)
    .await?;
    Ok(())
}

/// Revokes the live bot tokens `user_id` was shown when minting or reissuing
/// them, and returns their sessions. The bots stay, for an administrator to re-key.
///
/// A host-run connector's token never left the host, and a bot's own token is
/// left to the bot rule in [`Store::restore_to_space`].
async fn revoke_bot_tokens_shown_to(
    tx: &mut SqliteConnection,
    user_id: UserId,
    now: i64,
) -> Result<Vec<SessionId>, RemoveMemberError> {
    let sessions: Vec<SessionId> = sqlx::query_scalar!(
        r#"UPDATE bot_tokens SET revoked_at = ?
           WHERE created_by = ? AND revoked_at IS NULL AND bot_user_id != ?
             AND NOT EXISTS (
               SELECT 1 FROM installed_modules m
               JOIN connector_host_runs h ON h.module_id = m.id
               WHERE m.bot_user_id = bot_tokens.bot_user_id
             )
           RETURNING session_id AS "session_id!: SessionId""#,
        now,
        user_id,
        user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    for session_id in &sessions {
        revoke_session_rows(tx, *session_id, now).await?;
    }
    Ok(sessions)
}

/// Revokes the webhooks whose current URL `user_id` was shown, the way an
/// administrator's revoke does, recording each as `removed_by`'s act.
async fn revoke_webhooks_shown_to(
    tx: &mut SqliteConnection,
    user_id: UserId,
    removed_by: UserId,
    now: i64,
) -> Result<(), RemoveMemberError> {
    let principals: Vec<UserId> = sqlx::query_scalar!(
        r#"DELETE FROM webhooks WHERE token_issued_by = ?
           RETURNING user_id AS "user_id!: UserId""#,
        user_id
    )
    .fetch_all(&mut *tx)
    .await?;
    for principal in principals {
        record_moderation_audit(
            tx,
            ModerationAudit {
                actor_id: removed_by,
                subject_id: principal,
                action: ModerationAction::WebhookRevoke,
                reason: Some("its URL was held by a removed member"),
                until: None,
                created_at: now,
            },
        )
        .await?;
    }
    Ok(())
}

/// One removal, inside a transaction the caller owns.
///
/// Split out so the bulk path in [`super::members_bulk`] runs exactly this and
/// not a second implementation of it. A bulk verb that forgot the invite
/// revocation, or the session teardown, or the audit row, would be a quieter
/// removal than the single one for no reason a reader could find.
///
/// The last-administrator check sits after the insert on purpose, so a batch
/// removing every remaining administrator refuses as a whole rather than
/// leaving the deployment to whichever one happened to be last in the list.
pub(super) async fn remove_one(
    tx: &mut SqliteConnection,
    user_id: UserId,
    removal: Removal<'_>,
    now: i64,
) -> Result<Option<Vec<SessionId>>, RemoveMemberError> {
    let exists = sqlx::query_scalar!(
        r#"SELECT 1 AS "one!: i64" FROM users WHERE id = ? AND deleted_at IS NULL"#,
        user_id
    )
    .fetch_optional(&mut *tx)
    .await?;
    if exists.is_none() {
        return Err(RemoveMemberError::UserNotFound);
    }

    let standing = sqlx::query!(
        r#"SELECT reason, removed_by AS "removed_by: UserId", may_return AS "may_return!: bool"
           FROM space_removals WHERE user_id = ?"#,
        user_id
    )
    .fetch_optional(&mut *tx)
    .await?;
    if let Some(row) = standing {
        let same = row.reason.as_deref() == removal.reason && row.removed_by == Some(removal.by);
        if same && row.may_return == removal.may_return {
            return Ok(None);
        }
        if removal.may_return {
            // Nobody who is already out is kicked, least of all out of a standing removal.
            return Err(RemoveMemberError::UserNotFound);
        }
    }

    sqlx::query!(
        "INSERT INTO space_removals (user_id, reason, removed_by, removed_at, may_return)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(user_id) DO UPDATE SET
             reason = excluded.reason,
             removed_by = excluded.removed_by,
             removed_at = excluded.removed_at,
             may_return = excluded.may_return",
        user_id,
        removal.reason,
        removal.by,
        now,
        removal.may_return
    )
    .execute(&mut *tx)
    .await?;
    // A bot that is let in again is asked for these again.
    keep_discord_rights(tx, user_id, DiscordRights::default()).await?;
    drop_emoji_of_bot(tx, user_id).await?;

    if administrator_count(tx).await? == 0 {
        return Err(RemoveMemberError::LastAdministrator);
    }

    let mut revoked: Vec<SessionId> = sqlx::query!(
        r#"SELECT id AS "id!: SessionId" FROM sessions
           WHERE user_id = ? AND revoked_at IS NULL"#,
        user_id
    )
    .fetch_all(&mut *tx)
    .await?
    .into_iter()
    .map(|row| row.id)
    .collect();
    for session_id in &revoked {
        revoke_session_rows(tx, *session_id, now).await?;
    }

    drop_private_threads(tx, user_id).await?;
    if removal.may_return {
        drop_roles(tx, user_id).await?;
        record_removal(tx, user_id, removal, now).await?;
        return Ok(Some(revoked));
    }

    // Their unspent invites go too, or a removal hands out the way back in.
    sqlx::query!(
        "UPDATE invites SET revoked_at = ? WHERE created_by = ? AND revoked_at IS NULL",
        now,
        user_id
    )
    .execute(&mut *tx)
    .await?;
    revoked.extend(revoke_bot_tokens_shown_to(tx, user_id, now).await?);
    revoke_webhooks_shown_to(tx, user_id, removal.by, now).await?;
    record_removal(tx, user_id, removal, now).await?;
    Ok(Some(revoked))
}

/// Takes the roles somebody was given, not those a bot holds by being that bot.
async fn drop_roles(tx: &mut SqliteConnection, user_id: UserId) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "DELETE FROM member_roles WHERE user_id = ? AND role_id NOT IN
           (SELECT id FROM roles WHERE managed_bot_id IS NOT NULL OR is_bots_role = 1)",
        user_id
    )
    .execute(&mut *tx)
    .await?;
    Ok(())
}

/// Being in one is a right somebody was given, like a role, so coming back does not restore it.
async fn drop_private_threads(tx: &mut SqliteConnection, user: UserId) -> Result<(), sqlx::Error> {
    sqlx::query(
        "DELETE FROM thread_members WHERE user_id = ? AND channel_id IN
           (SELECT id FROM channels WHERE private_under IS NOT NULL)",
    )
    .bind(user)
    .execute(&mut *tx)
    .await?;
    Ok(())
}

async fn record_removal(
    tx: &mut SqliteConnection,
    user_id: UserId,
    removal: Removal<'_>,
    now: i64,
) -> Result<(), sqlx::Error> {
    let action = match removal.may_return {
        true => ModerationAction::Kick,
        false => ModerationAction::Remove,
    };
    let entry = ModerationAudit {
        actor_id: removal.by,
        subject_id: user_id,
        action,
        reason: removal.reason,
        until: None,
        created_at: now,
    };
    record_moderation_audit(tx, entry).await
}
