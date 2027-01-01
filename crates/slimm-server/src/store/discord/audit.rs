// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Both audit logs in the order of their numbers, for the Discord-shaped log.
//!
//! An entry's number is its time, then which log it is in, then the end of its row id, so it is
//! known without being stored and sorts like Discord's.

use slimm_discord::ids::{EPOCH_MS, Snowflake};
use sqlx::sqlite::Sqlite;
use sqlx::{QueryBuilder, Row};
use uuid::Uuid;

use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{AdminAuditEntry, Store};

const LOG_BIT: i64 = 1 << 21;
const ROW_MASK: i64 = LOG_BIT - 1;

/// One line of the moderation log, with where it happened.
#[derive(Debug, Clone)]
pub struct ModerationLine {
    pub id: i64,
    pub actor_id: Option<UserId>,
    pub subject_id: UserId,
    pub action: String,
    pub reason: Option<String>,
    pub until: Option<i64>,
    pub created_at: i64,
    pub channel_id: Option<ChannelId>,
    pub message_id: Option<MessageId>,
    pub amount: Option<i64>,
}

#[derive(Debug, Clone)]
pub enum AuditLine {
    Moderation(ModerationLine),
    Admin(AdminAuditEntry),
}

impl AuditLine {
    pub fn number(&self) -> Snowflake {
        let (created_at, id, log) = match self {
            Self::Moderation(line) => (line.created_at, line.id, 0),
            Self::Admin(line) => (line.created_at, line.id, LOG_BIT),
        };
        let since = created_at.max(0).cast_unsigned().saturating_sub(EPOCH_MS);
        Snowflake((since << 22) | (id & ROW_MASK | log).cast_unsigned())
    }
}

/// One of the acts asked for: its name in the log, and the reason column when two acts share a name.
pub type Act = (&'static str, Option<&'static str>);

#[derive(Debug, Clone, Copy)]
pub enum Edge {
    Before(Snowflake),
    /// Turns the order round: the ones right after it come first.
    After(Snowflake),
    /// Rows written after these two, in the order they were written: a row's time can be
    /// earlier than that of one already read, its id cannot.
    Rows(LastRows),
}

/// The newest row of each log.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct LastRows {
    pub moderation: i64,
    pub admin: i64,
}

/// Which lines to read. An empty list of acts leaves that log out.
#[derive(Debug, Clone, Default)]
pub struct AuditSearch {
    pub moderation: Vec<Act>,
    pub admin: Vec<Act>,
    pub actor: Option<UserId>,
    /// Everything the wanted target may be: one number can be a person's and a channel's.
    pub target: Option<Vec<Uuid>>,
    pub edge: Option<Edge>,
    pub limit: i64,
}

fn push_acts(query: &mut QueryBuilder<Sqlite>, acts: &[Act]) {
    query.push(" WHERE (");
    for (nth, (action, reason)) in acts.iter().enumerate() {
        query.push(if nth == 0 {
            "(action = "
        } else {
            " OR (action = "
        });
        query.push_bind(*action);
        if let Some(reason) = reason {
            query.push(" AND reason = ").push_bind(*reason);
        }
        query.push(")");
    }
    query.push(")");
}

fn push_actor(query: &mut QueryBuilder<Sqlite>, actor: Option<UserId>) {
    if let Some(actor) = actor {
        query.push(" AND actor_id = ").push_bind(actor);
    }
}

/// The page and its order; `log` is the bit that tells this log's numbers from the other's.
fn push_page(query: &mut QueryBuilder<Sqlite>, search: &AuditSearch, log: i64) {
    let order = match search.edge {
        None => "created_at DESC, id DESC",
        Some(Edge::Before(number)) => {
            push_past(query, "<", number, log);
            "created_at DESC, id DESC"
        }
        Some(Edge::After(number)) => {
            push_past(query, ">", number, log);
            "created_at, id"
        }
        Some(Edge::Rows(last)) => {
            let last = if log == 0 {
                last.moderation
            } else {
                last.admin
            };
            query.push(" AND id > ").push_bind(last);
            "id"
        }
    };
    query.push(format!(" ORDER BY {order} LIMIT "));
    query.push_bind(search.limit);
}

fn push_past(query: &mut QueryBuilder<Sqlite>, than: &str, number: Snowflake, log: i64) {
    let ms = number.unix_ms().cast_signed();
    let low = (number.0 & ((1 << 22) - 1)).cast_signed();
    // The first condition is what the index can use.
    query
        .push(format!(" AND created_at {than}= "))
        .push_bind(ms);
    query.push(" AND (created_at, id & ").push_bind(ROW_MASK);
    query.push(" | ").push_bind(log);
    query.push(format!(") {than} (")).push_bind(ms);
    query.push(", ").push_bind(low).push(")");
}

impl Store {
    /// The lines asked for, newest first, or oldest first behind [`Edge::After`].
    pub async fn audit_lines(&self, search: &AuditSearch) -> anyhow::Result<Vec<AuditLine>> {
        let mut lines = Vec::new();
        if !search.moderation.is_empty() {
            let found = self.moderation_lines(search).await?;
            lines.extend(found.into_iter().map(AuditLine::Moderation));
        }
        if !search.admin.is_empty() {
            let found = self.admin_lines(search).await?;
            lines.extend(found.into_iter().map(AuditLine::Admin));
        }
        lines.arrange_by_key(AuditLine::number);
        if matches!(search.edge, None | Some(Edge::Before(_))) {
            lines.reverse();
        }
        lines.truncate(usize::try_from(search.limit).unwrap_or(0));
        Ok(lines)
    }

    pub async fn last_audit_rows(&self) -> anyhow::Result<LastRows> {
        let row = sqlx::query(
            "SELECT (SELECT COALESCE(MAX(id), 0) FROM moderation_audit_log),
                    (SELECT COALESCE(MAX(id), 0) FROM admin_audit_log)",
        );
        let row = row.fetch_one(&self.pool).await?;
        Ok(LastRows {
            moderation: row.try_get(0)?,
            admin: row.try_get(1)?,
        })
    }

    async fn moderation_lines(&self, search: &AuditSearch) -> anyhow::Result<Vec<ModerationLine>> {
        let mut query = QueryBuilder::new(
            "SELECT id, actor_id, subject_id, action, reason, until, created_at,
                    channel_id, message_id, amount FROM moderation_audit_log",
        );
        push_acts(&mut query, &search.moderation);
        push_actor(&mut query, search.actor);
        if let Some(target) = &search.target {
            query.push(" AND subject_id IN (");
            let mut any = query.separated(", ");
            for id in target {
                any.push_bind(*id);
            }
            query.push(")");
        }
        push_page(&mut query, search, 0);
        let rows = query.build().fetch_all(&self.pool).await?;
        let line = |row: sqlx::sqlite::SqliteRow| {
            Ok(ModerationLine {
                id: row.try_get("id")?,
                actor_id: row.try_get("actor_id")?,
                subject_id: row.try_get("subject_id")?,
                action: row.try_get("action")?,
                reason: row.try_get("reason")?,
                until: row.try_get("until")?,
                created_at: row.try_get("created_at")?,
                channel_id: row.try_get("channel_id")?,
                message_id: row.try_get("message_id")?,
                amount: row.try_get("amount")?,
            })
        };
        rows.into_iter().map(line).collect()
    }

    async fn admin_lines(&self, search: &AuditSearch) -> anyhow::Result<Vec<AdminAuditEntry>> {
        let mut query = QueryBuilder::new(
            "SELECT id, actor_id, action, target_id, detail, created_at
             FROM admin_audit_log",
        );
        push_acts(&mut query, &search.admin);
        push_actor(&mut query, search.actor);
        if let Some(target) = &search.target {
            query.push(" AND target_id IN (");
            let mut any = query.separated(", ");
            for id in target {
                any.push_bind(id.to_string());
            }
            query.push(")");
        }
        push_page(&mut query, search, LOG_BIT);
        let rows = query.build().fetch_all(&self.pool).await?;
        let line = |row: sqlx::sqlite::SqliteRow| {
            Ok(AdminAuditEntry {
                id: row.try_get("id")?,
                actor_id: row.try_get("actor_id")?,
                action: row.try_get("action")?,
                target_id: row.try_get("target_id")?,
                detail: row.try_get("detail")?,
                created_at: row.try_get("created_at")?,
            })
        };
        rows.into_iter().map(line).collect()
    }
}
