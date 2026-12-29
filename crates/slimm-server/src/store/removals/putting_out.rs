// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Putting somebody out, by kick or ban, and everything that is taken from them with it.

use sqlx::SqliteConnection;

use super::{RemoveMemberError, credentials};
use crate::ids::{SessionId, UserId};
use crate::store::bot_emoji::drop_emoji_of_bot;
use crate::store::discord::rights::{DiscordRights, keep_discord_rights};
use crate::store::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use crate::store::roles::administrator_count;
use crate::store::sessions::revoke_all_live;
use crate::store::{Store, Turn, now_ms};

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
}

/// One removal, inside a transaction the caller owns.
///
/// Split out so the bulk path in [`crate::store::members_bulk`] runs exactly this and
/// not a second implementation of it. A bulk verb that forgot the invite
/// revocation, or the session teardown, or the audit row, would be a quieter
/// removal than the single one for no reason a reader could find.
///
/// The last-administrator check sits after the insert on purpose, so a batch
/// removing every remaining administrator refuses as a whole rather than
/// leaving the deployment to whichever one happened to be last in the list.
pub(in crate::store) async fn remove_one(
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
        crate::store::join_checks::ban_marks(tx, user_id, now).await?;
    }
    // A bot that is let in again is asked for these again.
    keep_discord_rights(tx, user_id, DiscordRights::default()).await?;
    drop_emoji_of_bot(tx, user_id).await?;

    if administrator_count(tx).await? == 0 {
        return Err(RemoveMemberError::LastAdministrator);
    }

    let mut revoked = revoke_all_live(tx, user_id, None, now).await?;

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
