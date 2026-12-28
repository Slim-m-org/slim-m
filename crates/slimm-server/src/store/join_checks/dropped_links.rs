// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a waiting account had linked and let go of. Triggers write it down (migration 0445), the
//! view `barred_people` has a ban cover it.

use sqlx::SqliteConnection;

use super::WAIT_AT_MOST_MS;
use crate::ids::UserId;

/// Forgets it for somebody who is in. A standing ban keeps it until [`forget_of_member`] is asked
/// again when the ban is lifted.
pub(super) async fn forget_of_member(
    conn: &mut SqliteConnection,
    user: UserId,
) -> sqlx::Result<()> {
    sqlx::query(
        "DELETE FROM join_dropped_links WHERE user_id = ?1
            AND NOT EXISTS (SELECT 1 FROM pending_members WHERE user_id = ?1 AND held = 1)
            AND NOT EXISTS (SELECT 1 FROM space_removals WHERE user_id = ?1)",
    )
    .bind(user)
    .execute(conn)
    .await?;
    Ok(())
}

pub(super) async fn forget_old(conn: &mut SqliteConnection, now: i64) -> sqlx::Result<u64> {
    let gone = sqlx::query(
        "DELETE FROM join_dropped_links WHERE dropped_at <= ?
            AND NOT EXISTS (SELECT 1 FROM space_removals r
                             WHERE r.user_id = join_dropped_links.user_id)",
    )
    .bind(now - WAIT_AT_MOST_MS)
    .execute(conn)
    .await?;
    Ok(gone.rows_affected())
}
