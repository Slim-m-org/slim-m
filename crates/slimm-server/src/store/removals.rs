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

use super::Store;
use crate::ids::UserId;

mod clearing;
mod credentials;
pub(super) mod held;
mod lifting;
mod listing;
mod putting_out;

pub use lifting::Lifted;
pub(super) use lifting::end_kick;
pub use listing::SpaceRemoval;
pub use putting_out::Removal;
pub(super) use putting_out::remove_one;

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

    /// Whether `user_id` is removed from the Space.
    pub async fn is_removed(&self, user_id: UserId) -> anyhow::Result<bool> {
        let mut conn = self.pool.acquire().await?;
        Ok(removed(&mut conn, user_id).await?)
    }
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
