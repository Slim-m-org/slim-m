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

use crate::store::Turn;
use sqlx::SqliteConnection;

use super::bot_emoji::drop_emoji_of_bot;
use super::discord::rights::{DiscordRights, keep_discord_rights};
use super::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use super::roles::administrator_count;
use super::sessions::revoke_session_rows;
use super::{Store, now_ms};
use crate::ids::{SessionId, UserId};

mod clearing;
mod credentials;
pub(super) mod held;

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
    /// The account is gone, and only its ban is left to lift.
    pub account_deleted: bool,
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

/// A removal that was lifted.
#[derive(Debug)]
pub struct Lifted {
    pub is_kick: bool,
    /// Whom the ban of a deleted account covered, as copied people. Nothing here names them anymore.
    pub people: Vec<i64>,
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
    /// Refuses, as a write of a credential does, an actor who was put out before the turn began.
    pub async fn still_here(&self, turn: &mut Turn, actor: UserId) -> anyhow::Result<()> {
        must_be_here(&mut turn.tx, actor).await
    }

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
        let turn = self.turn().await?;
        self.apply_removal_in(turn, user_id, removal).await
    }

    /// [`Self::apply_removal`] in a turn the caller judged under.
    pub async fn apply_removal_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
        removal: Removal<'_>,
    ) -> Result<Option<Vec<SessionId>>, RemoveMemberError> {
        let now = now_ms();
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
        let turn = self.turn().await?;
        let lifted = self.lift_removal_in(turn, user_id, restored_by).await?;
        Ok(lifted.map(|lifted| lifted.is_kick))
    }

    /// [`Self::lift_removal`] in a turn the caller judged under.
    pub async fn lift_removal_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
        restored_by: UserId,
    ) -> anyhow::Result<Option<Lifted>> {
        // Read in its turn, so that it is never older than the removal it lifts.
        let now = now_ms();

        let lifted = sqlx::query_scalar!(
            r#"DELETE FROM space_removals WHERE user_id = ? RETURNING may_return AS "kick!: bool""#,
            user_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let mut people = Vec::new();
        if lifted.is_some() {
            people = super::discord_import::forget_ban(&mut tx, user_id).await?;
            unrevoke_live_bot_session(&mut tx, user_id).await?;
            super::join_checks::unban_marks(&mut tx, user_id, now).await?;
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
        if lifted.is_some() {
            self.alarms.join_notice.ring();
        }
        Ok(lifted.map(|is_kick| Lifted { is_kick, people }))
    }

    /// Whether `user_id` is removed from the Space.
    pub async fn is_removed(&self, user_id: UserId) -> anyhow::Result<bool> {
        let mut conn = self.pool.acquire().await?;
        Ok(removed(&mut conn, user_id).await?)
    }

    /// Every removal in force, newest first, with enough identity to show a
    /// row for somebody the member list deliberately no longer carries. A deleted
    /// account is listed only while its ban still has something to end, so it can be lifted.
    pub async fn list_removals(&self) -> anyhow::Result<Vec<SpaceRemoval>> {
        let rows = sqlx::query!(
            r#"SELECT r.user_id AS "user_id!: UserId",
                      COALESCE(c.username, CASE WHEN u.deleted_at IS NULL THEN u.username
                                                ELSE 'deleted' END) AS "username!: String",
                      COALESCE(c.display_name, u.display_name) AS "display_name!: String",
                      r.reason, r.removed_by AS "removed_by?: UserId", r.removed_at,
                      r.may_return AS "may_return!: bool",
                      u.deleted_at IS NOT NULL AS "account_deleted!: bool"
               FROM space_removals r
               JOIN users u ON u.id = r.user_id
               LEFT JOIN users c ON u.deleted_at IS NOT NULL AND c.deleted_at IS NULL AND c.id =
                    (SELECT p.user_id FROM discord_members m
                       JOIN imported_people p ON p.snowflake = m.snowflake
                      WHERE m.user_id = r.user_id LIMIT 1)
               WHERE u.deleted_at IS NULL
                  OR (r.may_return = 0
                      AND (EXISTS (SELECT 1 FROM discord_members m WHERE m.user_id = r.user_id)
                           OR EXISTS (SELECT 1 FROM join_marks m WHERE m.user_id = r.user_id)
                           OR EXISTS (SELECT 1 FROM join_addresses a WHERE a.user_id = r.user_id)))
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
                account_deleted: r.account_deleted,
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

/// Whoever asks is no longer a member, or is a bot whose token was revoked.
#[derive(Debug)]
pub struct PutOut;

impl std::fmt::Display for PutOut {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("the author is not a member")
    }
}

impl std::error::Error for PutOut {}

/// Refuses an author who was removed, whose account is deleted, or whose bot token is revoked.
/// Called in the transaction that stores a credential, so that none outlives its author.
///
/// The principal of a module has no token by design and is judged as a person is.
pub(super) async fn must_be_here(
    conn: &mut SqliteConnection,
    user_id: UserId,
) -> anyhow::Result<()> {
    let is_here = sqlx::query_scalar!(
        r#"SELECT (deleted_at IS NULL
                   AND NOT EXISTS (SELECT 1 FROM space_removals WHERE user_id = users.id)
                   AND (NOT EXISTS (SELECT 1 FROM bot_tokens WHERE bot_user_id = users.id)
                        OR EXISTS (SELECT 1 FROM bot_tokens
                                   WHERE bot_user_id = users.id AND revoked_at IS NULL))
                  ) AS "is_here!: bool"
           FROM users WHERE id = ?"#,
        user_id
    )
    .fetch_optional(conn)
    .await?;
    match is_here {
        Some(true) => Ok(()),
        _ => Err(PutOut.into()),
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
    if !removal.may_return {
        super::join_checks::ban_marks(tx, user_id, now).await?;
    }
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
    let whose = credentials::Holder {
        user_id,
        removed_by: removal.by,
        now,
    };
    revoked.extend(credentials::revoke_shown_to(tx, whose).await?);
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
