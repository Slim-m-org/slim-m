// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The secret behind every hash the join checks keep. It is random and sealed under the data key,
//! so the database alone is not enough to try an address against a mark.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use sqlx::SqliteConnection;

use crate::data_key::{DataKey, random_bytes};
use crate::store::Store;

const META: &str = "join_marks_key";
const CONTEXT: &str = "join marks";
/// Everything that is worth nothing without the secret it was hashed with.
const HASHED: [&str; 4] = ["join_marks", "join_addresses", "join_codes", "join_mails"];

async fn read(conn: &mut SqliteConnection, key: &DataKey) -> sqlx::Result<Option<[u8; 32]>> {
    let sealed: Option<String> = sqlx::query_scalar("SELECT value FROM server_meta WHERE key = ?")
        .bind(META)
        .fetch_optional(conn)
        .await?;
    Ok(sealed
        .filter(|sealed| DataKey::is_sealed(sealed))
        .and_then(|sealed| key.open(CONTEXT, &sealed).ok())
        .and_then(|text| BASE64.decode(text).ok()?.try_into().ok()))
}

async fn write(
    conn: &mut SqliteConnection,
    key: &DataKey,
    secret: &[u8; 32],
) -> anyhow::Result<()> {
    sqlx::query(
        "INSERT INTO server_meta (key, value) VALUES (?, ?)
         ON CONFLICT (key) DO UPDATE SET value = excluded.value",
    )
    .bind(META)
    .bind(key.seal(CONTEXT, &BASE64.encode(secret))?)
    .execute(conn)
    .await?;
    Ok(())
}

/// Seals the secret again under `new`, so that marks and proven addresses outlive a new data key.
pub(in crate::store) async fn reseal_marks_key(
    conn: &mut SqliteConnection,
    old: &DataKey,
    new: &DataKey,
) -> anyhow::Result<()> {
    if let Some(secret) = read(conn, old).await? {
        write(conn, new, &secret).await?;
    }
    Ok(())
}

impl Store {
    /// The secret, made at the first use. Ask for it before a turn: that use is a write.
    pub(in crate::store) async fn join_marks_key(&self) -> anyhow::Result<[u8; 32]> {
        self.derived_keys
            .join_marks
            .get_or_try_init(|| self.load_or_make_marks_key())
            .await
            .copied()
    }

    /// A secret that a lost data key sealed is replaced, and what was hashed with it goes.
    async fn load_or_make_marks_key(&self) -> anyhow::Result<[u8; 32]> {
        let mut reader = self.pool.acquire().await?;
        if let Some(secret) = read(&mut reader, &self.data_key).await? {
            return Ok(secret);
        }
        drop(reader);
        let mut tx = self.begin_write().await?;
        if let Some(secret) = read(&mut tx, &self.data_key).await? {
            return Ok(secret);
        }
        for table in HASHED {
            sqlx::query(sqlx::AssertSqlSafe(format!("DELETE FROM {table}")))
                .execute(&mut *tx)
                .await?;
        }
        let secret = random_bytes();
        write(&mut tx, &self.data_key, &secret).await?;
        tx.commit().await?;
        Ok(secret)
    }
}
