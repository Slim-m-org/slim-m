// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which stored files the second place has; see `crate::media::second_files`.

use super::{Store, now_ms};

/// Every sealed file that has to have a second copy, with what it holds now.
const WANTED: &str = "WITH wanted (name, sha256, is_picture) AS (
     SELECT stored_name, stored_sha256, 0 FROM sealed_blobs
     UNION ALL SELECT stored_name, stored_sha256, 0 FROM lost_sealed_blobs
     UNION ALL SELECT stored_name, stored_sha256, 1 FROM profile_files
                WHERE stored_name <> name) ";

const BEGIN: &str = "INSERT INTO second_files (name, at, sha256)
     SELECT ?1, max(?2, coalesce(max(at) + 1, 0)), x'' FROM second_files WHERE name = ?1
     RETURNING at";
const END: &str = "UPDATE second_files SET sha256 = ? WHERE name = ? AND at = ?";

/// One copy in the store.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct SecondFile {
    pub name: String,
    pub at: i64,
}

impl Store {
    /// Whether `name` is a picture and not an attachment, if it is wanted and the second place
    /// does not have it as it is now.
    pub async fn second_file_missing(&self, name: &str) -> anyhow::Result<Option<bool>> {
        let sql = format!(
            "{WANTED} SELECT is_picture FROM wanted WHERE name = ?1 AND NOT EXISTS
                 (SELECT 1 FROM second_files s WHERE s.name = ?1 AND s.sha256 = wanted.sha256)"
        );
        let row = sqlx::query_scalar(sqlx::AssertSqlSafe(sql)).bind(name);
        Ok(row.fetch_optional(&self.pool).await?)
    }

    /// Names of files the second place does not have as they are now.
    pub async fn second_files_missing(&self, limit: i64) -> anyhow::Result<Vec<String>> {
        let sql = format!(
            "{WANTED} SELECT name FROM wanted WHERE NOT EXISTS
                 (SELECT 1 FROM second_files s WHERE s.name = wanted.name AND s.sha256 = wanted.sha256)
             LIMIT ?"
        );
        let rows = sqlx::query_scalar(sqlx::AssertSqlSafe(sql)).bind(limit);
        Ok(rows.fetch_all(&self.pool).await?)
    }

    /// Every file the second place has as it is now, and whether it is a picture.
    pub async fn second_files_kept(&self) -> anyhow::Result<Vec<(String, bool)>> {
        let sql = format!(
            "{WANTED} SELECT name, is_picture FROM wanted WHERE EXISTS
                 (SELECT 1 FROM second_files s WHERE s.name = wanted.name AND s.sha256 = wanted.sha256)"
        );
        Ok(sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .fetch_all(&self.pool)
            .await?)
    }

    /// A time for a new copy of `name`, later than that of every earlier one.
    pub async fn begin_second_file(&self, name: &str) -> anyhow::Result<i64> {
        let at = sqlx::query_scalar(BEGIN).bind(name).bind(now_ms());
        Ok(at.fetch_one(&self.writer).await?)
    }

    /// [`Store::begin_second_file`] for many, in one commit.
    pub async fn begin_second_files(&self, names: Vec<String>) -> anyhow::Result<Vec<SecondFile>> {
        let mut tx = self.begin_write().await?;
        let mut files = Vec::with_capacity(names.len());
        for name in names {
            let at = sqlx::query_scalar(BEGIN).bind(&name).bind(now_ms());
            let at = at.fetch_one(&mut *tx).await?;
            files.push(SecondFile { name, at });
        }
        tx.commit().await?;
        Ok(files)
    }

    pub async fn end_second_file(&self, file: &SecondFile, sha256: &[u8]) -> anyhow::Result<()> {
        let ended = sqlx::query(END).bind(sha256).bind(&file.name).bind(file.at);
        ended.execute(&self.writer).await?;
        Ok(())
    }

    /// [`Store::end_second_file`] for many, in one commit.
    pub async fn end_second_files(&self, files: &[(SecondFile, [u8; 32])]) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for (file, sha256) in files {
            let ended = sqlx::query(END).bind(&sha256[..]);
            let ended = ended.bind(&file.name).bind(file.at);
            ended.execute(&mut *tx).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// The newest copy of `name` that the store has.
    pub async fn second_file(&self, name: &str) -> anyhow::Result<Option<SecondFile>> {
        let newest = sqlx::query_as(
            "SELECT name, at FROM second_files WHERE name = ? AND sha256 <> x''
             ORDER BY at DESC LIMIT 1",
        );
        Ok(newest.bind(name).fetch_optional(&self.pool).await?)
    }

    /// Copies nobody needs: of files that are gone, and older ones of files that have a newer one.
    /// One without a sum may be on its way.
    pub async fn second_files_to_drop(&self) -> anyhow::Result<Vec<SecondFile>> {
        let sql = format!(
            "{WANTED} SELECT s.name, s.at FROM second_files s
             WHERE NOT EXISTS (SELECT 1 FROM wanted WHERE wanted.name = s.name)
                OR EXISTS (SELECT 1 FROM second_files newer
                           WHERE newer.name = s.name AND newer.at > s.at AND newer.sha256 <> x'')
             ORDER BY s.name, s.at"
        );
        let rows = sqlx::query_as(sqlx::AssertSqlSafe(sql));
        Ok(rows.fetch_all(&self.pool).await?)
    }

    pub async fn forget_second_files(&self, files: &[SecondFile]) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for file in files {
            sqlx::query("DELETE FROM second_files WHERE name = ? AND at = ?")
                .bind(&file.name)
                .bind(file.at)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Whether the store still has to hear about a file.
    pub async fn second_files_wait(&self) -> anyhow::Result<bool> {
        Ok(!self.second_files_to_drop().await?.is_empty()
            || !self.second_files_missing(1).await?.is_empty())
    }
}
