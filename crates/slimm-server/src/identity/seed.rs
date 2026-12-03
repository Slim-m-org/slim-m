// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The identity seed at rest: raw until the data key is recoverable, sealed under it after.
//!
//! [`read_seed`] is the only function that reads the seed, so a database copy without the key
//! cannot sign a handshake once [`seal`] has run. See docs/research/sealed-transport-plan-2026-12.md 3.9.

use anyhow::Context;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use ed25519_dalek::SigningKey;
use rand_core::{OsRng, RngCore};
use sqlx::{Row, SqlitePool};

use super::{PUBLIC_KEY_BYTES, ServerIdentity};
use crate::data_key::DataKey;
use crate::data_key::source::Probe;

const SEED_CONTEXT: &str = "server-identity-seed-v1";

/// The seed, opened with `key` when it is sealed.
pub async fn read_seed(pool: &SqlitePool, key: &DataKey) -> anyhow::Result<[u8; 32]> {
    let row = sqlx::query("SELECT secret_key, secret_key_sealed FROM server_identity WHERE id = 1")
        .fetch_one(pool)
        .await?;
    let raw: Vec<u8> = row.try_get("secret_key")?;
    let sealed: Option<String> = row.try_get("secret_key_sealed")?;
    let Some(sealed) = sealed else {
        return raw
            .try_into()
            .map_err(|_| anyhow::anyhow!("stored server identity secret is not 32 bytes"));
    };
    let encoded = key
        .open_prefixed("enc1:", SEED_CONTEXT, &sealed)
        .context("the data key does not open the sealed server identity")?;
    BASE64
        .decode(encoded)?
        .try_into()
        .map_err(|_| anyhow::anyhow!("sealed server identity secret is not 32 bytes"))
}

pub async fn is_sealed(pool: &SqlitePool) -> anyhow::Result<bool> {
    let sealed: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM server_identity WHERE id = 1 AND secret_key_sealed IS NOT NULL)",
    )
    .fetch_one(pool)
    .await?;
    Ok(sealed)
}

/// Whether `key` opens the sealed seed; a seed still stored raw has nothing to open.
pub async fn probe(pool: &SqlitePool, key: &DataKey) -> anyhow::Result<Probe> {
    if !is_sealed(pool).await? {
        return Ok(Probe::NoRows);
    }
    Ok(if read_seed(pool, key).await.is_ok() {
        Probe::Opens
    } else {
        Probe::Fails
    })
}

/// Seals the raw seed under `key` and overwrites the raw column with 32 zero bytes, which keeps
/// the column's length check. Whether this call sealed it.
///
/// Runs on one connection with `secure_delete` on, so the freed bytes are zeroed, and then
/// truncates the WAL so no earlier frame keeps the raw seed.
pub async fn seal(pool: &SqlitePool, key: &DataKey) -> anyhow::Result<bool> {
    let mut conn = pool.acquire().await?;
    let row = sqlx::query("SELECT secret_key, secret_key_sealed FROM server_identity WHERE id = 1")
        .fetch_optional(&mut *conn)
        .await?;
    let Some(row) = row else {
        return Ok(false);
    };
    let already: Option<String> = row.try_get("secret_key_sealed")?;
    if already.is_some() {
        return Ok(false);
    }
    let raw: Vec<u8> = row.try_get("secret_key")?;
    let encoded = BASE64.encode(&raw);
    let sealed = key.seal_prefixed("enc1:", SEED_CONTEXT, &encoded)?;
    anyhow::ensure!(
        key.open_prefixed("enc1:", SEED_CONTEXT, &sealed)? == encoded,
        "the sealed seed does not read back"
    );

    let before: i64 = sqlx::query_scalar("PRAGMA secure_delete")
        .fetch_one(&mut *conn)
        .await?;
    sqlx::query("PRAGMA secure_delete = ON")
        .execute(&mut *conn)
        .await?;
    let done = sqlx::query(
        "UPDATE server_identity SET secret_key_sealed = ?, secret_key = zeroblob(32) \
         WHERE id = 1 AND secret_key_sealed IS NULL AND secret_key = ?",
    )
    .bind(&sealed)
    .bind(&raw)
    .execute(&mut *conn)
    .await;
    if before == 0 {
        sqlx::query("PRAGMA secure_delete = OFF")
            .execute(&mut *conn)
            .await?;
    }
    let sealed_now = done?.rows_affected() == 1;
    truncate_wal(&mut conn).await?;
    Ok(sealed_now)
}

async fn truncate_wal(conn: &mut sqlx::SqliteConnection) -> anyhow::Result<()> {
    for _ in 0..20 {
        let busy: i64 = sqlx::query("PRAGMA wal_checkpoint(TRUNCATE)")
            .fetch_one(&mut *conn)
            .await?
            .try_get(0)?;
        if busy == 0 {
            return Ok(());
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    anyhow::bail!("the write-ahead log could not be truncated; a reader kept it busy")
}

/// Replaces the identity with a fresh raw one, for `SLIMM_DATA_KEY_ALLOW_NEW` over a seed the key
/// cannot open. Every pinned client sees a changed identity afterwards.
pub async fn remint(pool: &SqlitePool) -> anyhow::Result<ServerIdentity> {
    let mut seed = [0u8; 32];
    OsRng.fill_bytes(&mut seed);
    let public_key: [u8; PUBLIC_KEY_BYTES] =
        SigningKey::from_bytes(&seed).verifying_key().to_bytes();
    sqlx::query(
        "UPDATE server_identity SET secret_key = ?, public_key = ?, secret_key_sealed = NULL, \
         created_at = ? WHERE id = 1",
    )
    .bind(seed.as_slice())
    .bind(public_key.as_slice())
    .bind(crate::store::now_ms())
    .execute(pool)
    .await?;
    Ok(ServerIdentity { public_key })
}
