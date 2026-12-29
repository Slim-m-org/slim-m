// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where an account came from, as keyed hashes, and whether somebody banned came from there.
//! Nothing outside this file reads them, and no route, log or report names one.

use sqlx::SqliteConnection;

use super::{WAIT_AT_MOST_MS, dropped_links, tag};
use crate::ids::{DeviceId, UserId};
use crate::store::{Store, now_ms};

/// A mark that fits more members than this says nothing about any of them: a school, a mobile
/// network, or a proxy that hides everybody's address.
const FITS_AT_MOST: i64 = 4;
/// A mark still in use is written at most this often.
const SEEN_STEP_MS: i64 = 6 * 60 * 60 * 1000;
const PER_ACCOUNT: i64 = 20;

/// What a request says about where somebody comes from.
#[derive(Debug, Clone, Default)]
pub struct Arrival {
    /// The network address as the limiter keys it; `None` when it says nothing about anybody.
    pub address: Option<String>,
    /// The random id an install of the app sends.
    pub install_id: Option<String>,
    /// The device a session was opened on, once there is one.
    pub device_id: Option<DeviceId>,
}

pub(super) struct Tag {
    tag: [u8; 32],
    device_id: Option<DeviceId>,
}

impl Arrival {
    pub(super) fn tags(&self, key: &[u8; 32]) -> Vec<Tag> {
        let address = self.address.as_deref().map(|address| Tag {
            tag: tag(key, "address", address),
            device_id: None,
        });
        let install = self.install_id.as_deref().map(|install| Tag {
            tag: tag(key, "install", install),
            device_id: self.device_id,
        });
        address.into_iter().chain(install).collect()
    }
}

/// Whether somebody banned lately came from the same place, and few enough others do. Who waits
/// or is banned does not count among the others, so no number of new accounts wears a mark out.
pub(super) async fn is_recognised(
    conn: &mut SqliteConnection,
    tags: &[Tag],
    now: i64,
) -> sqlx::Result<bool> {
    for Tag { tag, .. } in tags {
        let found: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM join_marks WHERE tag = ?1 AND banned_at > ?2)
                AND (SELECT COUNT(*) FROM join_marks m
                      WHERE m.tag = ?1 AND m.banned_at IS NULL
                        AND NOT EXISTS (SELECT 1 FROM held_members h
                                         WHERE h.user_id = m.user_id)) <= ?3",
        )
        .bind(tag.as_slice())
        .bind(now - WAIT_AT_MOST_MS)
        .bind(FITS_AT_MOST)
        .fetch_one(&mut *conn)
        .await?;
        if found {
            return Ok(true);
        }
    }
    Ok(false)
}

pub(super) async fn store(
    conn: &mut SqliteConnection,
    user: UserId,
    tags: &[Tag],
    now: i64,
) -> sqlx::Result<()> {
    for Tag { tag, device_id } in tags {
        sqlx::query(
            "INSERT INTO join_marks (user_id, tag, device_id, seen_at) VALUES (?, ?, ?, ?)
             ON CONFLICT (user_id, tag) DO UPDATE SET
                 seen_at = excluded.seen_at,
                 device_id = COALESCE(excluded.device_id, device_id)",
        )
        .bind(user)
        .bind(tag.as_slice())
        .bind(*device_id)
        .bind(now)
        .execute(&mut *conn)
        .await?;
    }
    sqlx::query(
        "DELETE FROM join_marks WHERE user_id = ?1 AND banned_at IS NULL AND tag NOT IN
             (SELECT tag FROM join_marks WHERE user_id = ?1 ORDER BY seen_at DESC LIMIT ?2)",
    )
    .bind(user)
    .bind(PER_ACCOUNT)
    .execute(conn)
    .await?;
    Ok(())
}

/// Remembers where somebody who is being banned came from.
pub(in crate::store) async fn ban_marks(
    conn: &mut SqliteConnection,
    user: UserId,
    now: i64,
) -> sqlx::Result<()> {
    sqlx::query("UPDATE join_marks SET banned_at = ? WHERE user_id = ?")
        .bind(now)
        .bind(user)
        .execute(conn)
        .await?;
    Ok(())
}

/// Ends what a ban left behind, all of it for an account that is deleted. Whoever was waiting when
/// they were banned waits again from now.
pub(in crate::store) async fn unban_marks(
    conn: &mut SqliteConnection,
    user: UserId,
    now: i64,
) -> sqlx::Result<()> {
    let is_deleted: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM users WHERE id = ? AND deleted_at IS NOT NULL)",
    )
    .bind(user)
    .fetch_one(&mut *conn)
    .await?;
    if is_deleted {
        for sql in [
            "DELETE FROM join_marks WHERE user_id = ?",
            "DELETE FROM join_addresses WHERE user_id = ?",
            "DELETE FROM join_dropped_links WHERE user_id = ?",
        ] {
            sqlx::query(sql).bind(user).execute(&mut *conn).await?;
        }
        return Ok(());
    }
    sqlx::query("UPDATE join_marks SET banned_at = NULL, seen_at = ? WHERE user_id = ?")
        .bind(now)
        .bind(user)
        .execute(&mut *conn)
        .await?;
    sqlx::query(
        "UPDATE pending_members SET since = ?1
          WHERE user_id = ?2 AND EXISTS (SELECT 1 FROM held_members WHERE user_id = ?2)",
    )
    .bind(now)
    .bind(user)
    .execute(&mut *conn)
    .await?;
    dropped_links::forget_of_member(conn, user).await
}

pub(super) async fn forget_all(conn: &mut SqliteConnection) -> sqlx::Result<u64> {
    let gone = sqlx::query("DELETE FROM join_marks").execute(conn).await?;
    Ok(gone.rows_affected())
}

pub(super) async fn forget_old(conn: &mut SqliteConnection, now: i64) -> sqlx::Result<u64> {
    let gone = sqlx::query("DELETE FROM join_marks WHERE COALESCE(banned_at, seen_at) <= ?")
        .bind(now - WAIT_AT_MOST_MS)
        .execute(conn)
        .await?;
    Ok(gone.rows_affected())
}

impl Store {
    /// Keeps up where `user` comes from, for a ban that may follow. Writes nothing while the
    /// check is off, or while every mark is fresh.
    pub async fn note_arrival(&self, user: UserId, arrival: &Arrival) -> anyhow::Result<()> {
        if !self.returning_check_active().await? {
            return Ok(());
        }
        let now = now_ms();
        let key = self.join_marks_key().await?;
        let mut stale = Vec::new();
        for tag in arrival.tags(&key) {
            let is_fresh: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM join_marks WHERE user_id = ? AND tag = ? AND seen_at > ?
                                   AND (?4 IS NULL OR device_id = ?4))",
            )
            .bind(user)
            .bind(tag.tag.as_slice())
            .bind(now - SEEN_STEP_MS)
            .bind(tag.device_id)
            .fetch_one(&self.pool)
            .await?;
            if !is_fresh {
                stale.push(tag);
            }
        }
        // A session that is only renewed names its device and not the install behind it.
        let device = arrival.device_id.filter(|_| arrival.install_id.is_none());
        let is_device_stale = match device {
            Some(device) => {
                sqlx::query_scalar(
                    "SELECT EXISTS (SELECT 1 FROM join_marks
                                     WHERE user_id = ? AND device_id = ? AND seen_at <= ?)",
                )
                .bind(user)
                .bind(device)
                .bind(now - SEEN_STEP_MS)
                .fetch_one(&self.pool)
                .await?
            }
            None => false,
        };
        if stale.is_empty() && !is_device_stale {
            return Ok(());
        }
        let mut writer = self.loose_writer().await?;
        store(&mut writer, user, &stale, now).await?;
        if is_device_stale {
            sqlx::query("UPDATE join_marks SET seen_at = ? WHERE user_id = ? AND device_id = ?")
                .bind(now)
                .bind(user)
                .bind(device)
                .execute(&mut *writer)
                .await?;
        }
        Ok(())
    }
}
