// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which pictures are being made smaller, kept over a stop of the server.

use crate::store::Store;

impl Store {
    /// Notes that run `life` of the server begins with a picture. In how many runs it was begun
    /// and never ended, this one included.
    pub(crate) async fn begin_smaller_try(&self, sha256: &[u8], life: i64) -> anyhow::Result<i64> {
        Ok(sqlx::query_scalar(
            "INSERT INTO smaller_tries (sha256, life, tries) VALUES (?, ?, 1)
             ON CONFLICT (sha256) DO UPDATE SET
                 tries = tries + (life <> excluded.life), life = excluded.life
             RETURNING tries",
        )
        .bind(sha256)
        .bind(life)
        .fetch_one(&self.writer)
        .await?)
    }

    pub(crate) async fn end_smaller_try(&self, sha256: &[u8]) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM smaller_tries WHERE sha256 = ?")
            .bind(sha256)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Gives every picture a new chance.
    pub(crate) async fn forget_smaller_tries(&self) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM smaller_tries")
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
