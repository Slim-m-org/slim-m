// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The way back into a trial account whose sign-up answer never arrived.
//!
//! The secret is made by the app before it asks and is the only thing that proves it is the same
//! app: a name is shown to everybody and a code is passed around, and an install id is no secret.

use anyhow::Context;

use super::{Store, now_ms};
use crate::ids::UserId;

/// How long after a sign-up its key still answers.
const SIGNUP_KEY_MS: i64 = 10 * 60 * 1000;

/// Lets the sign-up that made `user_id` be repeated with the secret hashing to `key_hash`,
/// inside the transaction that makes the account.
pub(super) async fn keep_signup_key(
    conn: &mut sqlx::SqliteConnection,
    user_id: UserId,
    key_hash: &str,
) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE trial_accounts SET signup_key_hash = ?, signup_key_expires_at = ?
         WHERE user_id = ?",
    )
    .bind(key_hash)
    .bind(now_ms() + SIGNUP_KEY_MS)
    .bind(user_id)
    .execute(conn)
    .await?;
    Ok(())
}

/// What a sign-up key still says about the account it made.
pub enum RepeatedSignup {
    /// Its answer can be given again.
    SignIn(UserId),
    /// A sign-up key ends with a removal.
    Removed,
}

impl Store {
    /// The trial account that the same key, username and invite made a moment ago.
    pub async fn repeated_signup(
        &self,
        username: &str,
        invite_code: &str,
        key_hash: &str,
    ) -> anyhow::Result<Option<RepeatedSignup>> {
        let found: Option<(UserId, bool)> = sqlx::query_as(
            "SELECT u.id, EXISTS (SELECT 1 FROM space_removals s WHERE s.user_id = u.id)
             FROM trial_accounts t
             JOIN users u ON u.id = t.user_id
             JOIN invite_redemptions r ON r.user_id = u.id
             WHERE t.signup_key_hash = ? AND t.signup_key_expires_at > ?
               AND u.username = ? AND u.deleted_at IS NULL AND r.code = ?",
        )
        .bind(key_hash)
        .bind(now_ms())
        .bind(username)
        .bind(invite_code)
        .fetch_optional(&self.pool)
        .await
        .context("look for a repeated sign-up")?;
        Ok(found.map(|(id, is_removed)| match is_removed {
            true => RepeatedSignup::Removed,
            false => RepeatedSignup::SignIn(id),
        }))
    }
}
