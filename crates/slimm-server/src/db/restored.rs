// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the restore script leaves for the server to do in a database it has no key for.

use std::path::Path;

use anyhow::Context;
use sqlx::SqlitePool;

/// Beside the database: sign everyone out before serving. Written by `scripts/lib/restore_sessions.py`.
const REVOKE_SESSIONS: &str = "revoke-sessions-at-start";

/// Kept the same as the statements the script runs on a plain database itself.
const STATEMENTS: [&str; 5] = [
    "DELETE FROM access_tokens",
    "DELETE FROM ws_tickets",
    "DELETE FROM dropped_refresh_tokens",
    "UPDATE refresh_tokens SET revoked_at = unixepoch() * 1000 WHERE revoked_at IS NULL",
    "UPDATE sessions SET revoked_at = unixepoch() * 1000 WHERE revoked_at IS NULL",
];

/// Signs everyone out when a restore asked for it. The file goes only once that is committed.
pub async fn finish(pool: &SqlitePool, database: &Path) -> anyhow::Result<()> {
    let asked = database.with_file_name(REVOKE_SESSIONS);
    if !tokio::fs::try_exists(&asked).await.unwrap_or(false) {
        return Ok(());
    }
    let store = crate::store::Store::new(pool.clone());
    let mut tx = store.begin_write().await?;
    for statement in STATEMENTS {
        sqlx::query(statement).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    store.close().await;
    tokio::fs::remove_file(&asked)
        .await
        .with_context(|| format!("removing {}", asked.display()))?;
    tracing::info!("every session was revoked, as the restore asked");
    Ok(())
}
