// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The filtered reads of `admin_audit_log`, and the names a search text is compared with.
//! Matching text is done by the caller in Rust, so no user input ever reaches a LIKE pattern.

use std::collections::HashSet;

use sqlx::{QueryBuilder, Row, Sqlite};

use super::{AdminAuditEntry, Store};
use crate::ids::UserId;

/// The filters SQL can apply without reading a row's detail. `actions` of `Some(empty)` matches nothing.
#[derive(Debug, Clone, Default)]
pub struct AdminAuditFilter {
    pub before: Option<i64>,
    pub after_time: Option<i64>,
    pub before_time: Option<i64>,
    pub actor: Option<UserId>,
    pub actions: Option<Vec<String>>,
}

/// What a search text named: actors, target ids, and recorded names.
#[derive(Debug, Default)]
pub struct AdminAuditMatch {
    pub actors: HashSet<String>,
    pub targets: HashSet<String>,
    pub names: HashSet<String>,
}

/// A thing's id and one name it currently goes by.
pub struct AdminAuditNamed {
    pub id: String,
    pub name: String,
}

/// A live account's id and the names it is shown by.
pub struct AdminAuditPerson {
    pub id: String,
    pub names: Vec<String>,
}

/// A name some change to a thing recorded.
pub struct AdminAuditLoggedName {
    pub action: String,
    pub target_id: Option<String>,
    pub name: String,
}

/// Matches `ids` (hyphenated text) against a JSON expression; one bound parameter whatever the count.
fn push_among(builder: &mut QueryBuilder<Sqlite>, column: &str, ids: &str) {
    builder
        .push(column)
        .push(" IN (SELECT value FROM json_each(")
        .push_bind(ids.to_owned())
        .push("))");
}

fn json_list<'a>(values: impl Iterator<Item = &'a String>) -> String {
    serde_json::Value::from(values.map(String::as_str).collect::<Vec<_>>()).to_string()
}

/// Rows about an invite keep a live code as their target, which no filter may confirm.
const TARGET_IS_PUBLIC: &str = "action NOT GLOB 'invite.*'";

impl Store {
    /// Up to `limit` rows newest first that pass `filter`, name `target` and match `text`.
    pub async fn admin_changes_matching(
        &self,
        filter: &AdminAuditFilter,
        target: Option<&str>,
        text: Option<&AdminAuditMatch>,
        limit: i64,
    ) -> anyhow::Result<Vec<AdminAuditEntry>> {
        let mut builder = QueryBuilder::<Sqlite>::new(
            "SELECT id, actor_id, action, target_id, detail, created_at FROM admin_audit_log \
             WHERE id < ",
        );
        builder.push_bind(filter.before.unwrap_or(i64::MAX));
        if let Some(actor) = filter.actor {
            builder.push(" AND actor_id = ").push_bind(actor);
        }
        if let Some(after) = filter.after_time {
            builder.push(" AND created_at >= ").push_bind(after);
        }
        if let Some(until) = filter.before_time {
            builder.push(" AND created_at < ").push_bind(until);
        }
        if let Some(actions) = &filter.actions {
            builder.push(" AND ");
            push_among(&mut builder, "action", &json_list(actions.iter()));
        }
        if let Some(target) = target {
            push_target(&mut builder, &[target.to_owned()].into_iter().collect());
        }
        if let Some(text) = text {
            builder.push(" AND (0");
            if !text.actors.is_empty() {
                let actors = text
                    .actors
                    .iter()
                    .filter_map(|a| a.parse().ok().map(UserId));
                builder.push(" OR actor_id IN (");
                let mut separated = builder.separated(", ");
                for actor in actors {
                    separated.push_bind(actor);
                }
                builder.push(")");
            }
            if !text.names.is_empty() {
                builder.push(" OR ");
                push_among(
                    &mut builder,
                    "json_extract(detail, '$.name')",
                    &json_list(text.names.iter()),
                );
            }
            if !text.targets.is_empty() {
                builder.push(" OR (1");
                push_target(&mut builder, &text.targets);
                builder.push(")");
            }
            builder.push(")");
        }
        builder.push(" ORDER BY id DESC LIMIT ").push_bind(limit);
        let rows = builder.build().fetch_all(&self.pool).await?;
        rows.iter().map(entry_of).collect()
    }

    /// Every live account with its display name and nickname; a closed account's names are gone.
    pub async fn admin_audit_people(&self) -> anyhow::Result<Vec<AdminAuditPerson>> {
        let rows = sqlx::query(
            "SELECT u.id, u.display_name, n.nickname FROM users u
             LEFT JOIN member_nicknames n ON n.user_id = u.id
             WHERE u.deleted_at IS NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        rows.iter()
            .map(|row| {
                let mut names = vec![row.try_get::<String, _>(1)?];
                names.extend(row.try_get::<Option<String>, _>(2)?);
                Ok(AdminAuditPerson {
                    id: row.try_get::<UserId, _>(0)?.to_string(),
                    names,
                })
            })
            .collect()
    }

    /// The current names of channels, categories, roles and emoji.
    pub async fn admin_audit_current_names(&self) -> anyhow::Result<Vec<AdminAuditNamed>> {
        let rows = sqlx::query(
            "SELECT id, name FROM channels WHERE name != ''
             UNION ALL SELECT id, name FROM channel_categories
             UNION ALL SELECT id, name FROM roles
             UNION ALL SELECT id, name FROM custom_emoji",
        )
        .fetch_all(&self.pool)
        .await?;
        rows.iter()
            .map(|row| {
                let id: uuid::Uuid = row.try_get(0)?;
                Ok(AdminAuditNamed {
                    id: id.to_string(),
                    name: row.try_get(1)?,
                })
            })
            .collect()
    }

    /// Every module id the log has a change for.
    pub async fn admin_audit_module_ids(&self) -> anyhow::Result<Vec<String>> {
        Ok(sqlx::query_scalar(
            "SELECT DISTINCT target_id FROM admin_audit_log
             WHERE action GLOB 'module.*' AND target_id IS NOT NULL",
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// Each name a change recorded, once per action and target: what a deleted thing is still known by.
    pub async fn admin_audit_logged_names(&self) -> anyhow::Result<Vec<AdminAuditLoggedName>> {
        let rows = sqlx::query(
            "SELECT DISTINCT action, target_id, CAST(json_extract(detail, '$.name') AS TEXT)
             FROM admin_audit_log WHERE json_extract(detail, '$.name') IS NOT NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        rows.iter()
            .map(|row| {
                Ok(AdminAuditLoggedName {
                    action: row.try_get(0)?,
                    target_id: row.try_get(1)?,
                    name: row.try_get(2)?,
                })
            })
            .collect()
    }
}

fn entry_of(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<AdminAuditEntry> {
    Ok(AdminAuditEntry {
        id: row.try_get(0)?,
        actor_id: row.try_get(1)?,
        action: row.try_get(2)?,
        target_id: row.try_get(3)?,
        detail: row.try_get(4)?,
        created_at: row.try_get(5)?,
    })
}

/// Rows about one of `ids`: the target itself, another route id, or a changed overwrite.
fn push_target(builder: &mut QueryBuilder<Sqlite>, ids: &HashSet<String>) {
    let list = json_list(ids.iter());
    builder.push(" AND ").push(TARGET_IS_PUBLIC).push(" AND (");
    push_among(builder, "target_id", &list);
    for param in ["role_id", "user_id", "module_id", "id", "bot_id"] {
        builder.push(" OR ");
        push_among(
            builder,
            &format!("json_extract(detail, '$.params.{param}')"),
            &list,
        );
    }
    builder.push(
        " OR EXISTS (SELECT 1 FROM json_each(detail, '$.overwrites') o \
         WHERE json_extract(o.value, '$.id') IN (SELECT value FROM json_each(",
    );
    builder.push_bind(list);
    builder.push("))))");
}
