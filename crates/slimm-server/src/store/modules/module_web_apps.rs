// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module's web page (decision 0149), stored in the install's own transaction and read back by the page route.

use std::collections::HashMap;

use super::super::{Store, now_ms};

/// What a manifest's `web_app` says, without the page itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WebAppMeta {
    pub sha256: String,
    pub title: String,
    pub permission: Option<String>,
    pub max_players: u32,
    /// Whether the page asked to keep data other members can read.
    pub shared_data: bool,
}

/// A web app and its page, as an install writes them.
pub struct WebPage<'a> {
    pub title: &'a str,
    pub permission: Option<&'a str>,
    pub max_players: u32,
    /// Whether the page asked to keep data other members can read.
    pub shared_data: bool,
    pub sha256: &'a str,
    pub bytes: &'a [u8],
}

impl Store {
    /// Every installed module's web app, without any page bytes.
    pub async fn list_module_web_apps(&self) -> anyhow::Result<HashMap<String, WebAppMeta>> {
        let rows = sqlx::query!(
            r#"SELECT module_id AS "module_id!", sha256 AS "sha256!", title AS "title!",
                      permission, max_players AS "max_players!: i64",
                      shared_data AS "shared_data!: bool"
               FROM module_web_apps"#
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| {
                let meta = WebAppMeta {
                    sha256: r.sha256,
                    title: r.title,
                    permission: r.permission,
                    max_players: u32::try_from(r.max_players).unwrap_or(1),
                    shared_data: r.shared_data,
                };
                (r.module_id, meta)
            })
            .collect())
    }

    /// One module's web app, without the page bytes.
    pub async fn module_web_app(&self, module_id: &str) -> anyhow::Result<Option<WebAppMeta>> {
        let row = sqlx::query!(
            r#"SELECT sha256 AS "sha256!", title AS "title!", permission, max_players AS "max_players!: i64",
                      shared_data AS "shared_data!: bool"
               FROM module_web_apps WHERE module_id = ?"#,
            module_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|r| WebAppMeta {
            sha256: r.sha256,
            title: r.title,
            permission: r.permission,
            max_players: u32::try_from(r.max_players).unwrap_or(1),
            shared_data: r.shared_data,
        }))
    }

    /// The page stored for `module_id` when it is the one `sha256` names.
    pub async fn module_web_page(
        &self,
        module_id: &str,
        sha256: &str,
    ) -> anyhow::Result<Option<Vec<u8>>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT bytes AS "bytes!" FROM module_web_apps WHERE module_id = ? AND sha256 = ?"#,
            module_id,
            sha256
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Test support: the shipped write is the install transaction.
    pub async fn store_module_web_app(
        &self,
        module_id: &str,
        page: &WebPage<'_>,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        store_web_app_tx(&mut tx, module_id, Some(page)).await?;
        tx.commit().await?;
        self.touch_modules();
        Ok(())
    }
}

/// Records, replaces or (with `None`) removes a module's page inside the caller's transaction.
pub(in crate::store) async fn store_web_app_tx(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    module_id: &str,
    page: Option<&WebPage<'_>>,
) -> anyhow::Result<()> {
    let Some(page) = page else {
        sqlx::query!("DELETE FROM module_web_apps WHERE module_id = ?", module_id)
            .execute(&mut **tx)
            .await?;
        return Ok(());
    };
    let now = now_ms();
    let max_players = i64::from(page.max_players);
    sqlx::query!(
        "INSERT INTO module_web_apps (module_id, sha256, title, permission, max_players, shared_data, bytes, stored_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(module_id) DO UPDATE SET
             sha256 = excluded.sha256,
             title = excluded.title,
             permission = excluded.permission,
             max_players = excluded.max_players,
             shared_data = excluded.shared_data,
             bytes = excluded.bytes,
             stored_at = excluded.stored_at",
        module_id,
        page.sha256,
        page.title,
        page.permission,
        max_players,
        page.shared_data,
        page.bytes,
        now
    )
    .execute(&mut **tx)
    .await?;
    Ok(())
}

impl Store {
    /// Whether the session exists and has not been revoked.
    pub async fn session_is_live(&self, session_id: crate::ids::SessionId) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar!(
            r#"SELECT 1 AS "one!: i64" FROM sessions WHERE id = ? AND revoked_at IS NULL"#,
            session_id
        )
        .fetch_optional(&self.pool)
        .await?
        .is_some())
    }
}
