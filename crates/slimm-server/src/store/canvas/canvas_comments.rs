// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Comment threads pinned to canvas objects; see migration `0226_canvas_comments.sql`.

use std::collections::HashMap;

use sqlx::SqliteConnection;

use super::super::{Store, now_ms};
use super::canvas_state_version::{canvas_state_head, next_canvas_state_version};
use crate::ids::{CanvasCommentId, CanvasObjectId, ChannelId, UserId};

/// One comment, as the reads and the live frames carry it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CanvasComment {
    pub id: CanvasCommentId,
    pub channel_id: ChannelId,
    pub object_id: CanvasObjectId,
    pub author_id: Option<UserId>,
    pub body: String,
    pub created_at: i64,
    pub edited_at: Option<i64>,
    pub mentions: Vec<UserId>,
}

/// An object's whole thread and whether it is resolved.
#[derive(Debug)]
pub struct CanvasCommentThread {
    pub version: i64,
    pub resolved: bool,
    pub comments: Vec<CanvasComment>,
}

/// How many live comments an object holds, for the badge.
#[derive(Debug, PartialEq, Eq)]
pub struct CommentSummary {
    pub object_id: CanvasObjectId,
    pub count: i64,
    pub resolved: bool,
}

/// Why a comment write was refused.
#[derive(Debug)]
pub enum CommentError {
    /// No live object, or no live comment, with that id in this channel.
    NotFound,
    /// Someone else's comment, without `MANAGE_CANVAS`.
    NotAuthorized,
    /// The comment id already belongs to another comment.
    Conflict,
    /// The thread already holds [`MAX_COMMENTS_PER_OBJECT`] comments.
    Full,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for CommentError {
    fn from(err: sqlx::Error) -> Self {
        CommentError::Internal(err.into())
    }
}

impl From<anyhow::Error> for CommentError {
    fn from(err: anyhow::Error) -> Self {
        CommentError::Internal(err)
    }
}

/// Most live comments one object's thread holds, so a read stays one bounded page.
pub const MAX_COMMENTS_PER_OBJECT: i64 = 500;

/// What a create or edit stored; `version` is `None` when a replay changed nothing.
pub struct CommentWrite {
    pub comment: CanvasComment,
    pub version: Option<i64>,
    /// The create reopened a resolved thread.
    pub reopened: bool,
}

/// What a delete removed; `None` version means it was already gone.
pub struct CommentRemoval {
    pub version: Option<i64>,
}

type Tx<'a> = sqlx::Transaction<'a, sqlx::Sqlite>;

impl Store {
    /// The thread on `object_id`, or `None` when no live object has that id in `channel_id`.
    pub async fn list_canvas_comments(
        &self,
        channel_id: ChannelId,
        object_id: CanvasObjectId,
    ) -> anyhow::Result<Option<CanvasCommentThread>> {
        let mut tx = self.begin_read().await?;
        if !live_object(&mut tx, channel_id, object_id).await? {
            return Ok(None);
        }
        let version = canvas_state_head(&mut tx, channel_id).await?;
        let resolved = is_resolved(&mut tx, object_id).await?;
        let rows = sqlx::query!(
            r#"SELECT id AS "id: CanvasCommentId", channel_id AS "channel_id: ChannelId",
                      object_id AS "object_id: CanvasObjectId", author_id AS "author_id: UserId",
                      body, created_at, edited_at
               FROM canvas_comments
               WHERE object_id = ? AND deleted_at IS NULL ORDER BY id"#,
            object_id
        )
        .fetch_all(&mut *tx)
        .await?;
        let mentioned = sqlx::query!(
            r#"SELECT m.comment_id AS "comment_id: CanvasCommentId", m.user_id AS "user_id: UserId"
               FROM canvas_comment_mentions m
               JOIN canvas_comments c ON c.id = m.comment_id
               WHERE c.object_id = ? AND c.deleted_at IS NULL
               ORDER BY m.comment_id, m.user_id"#,
            object_id
        )
        .fetch_all(&mut *tx)
        .await?;
        tx.commit().await?;
        let mut mentions: HashMap<CanvasCommentId, Vec<UserId>> = HashMap::new();
        for row in mentioned {
            mentions
                .entry(row.comment_id)
                .or_default()
                .push(row.user_id);
        }
        let comments = rows
            .into_iter()
            .map(|row| CanvasComment {
                mentions: mentions.remove(&row.id).unwrap_or_default(),
                id: row.id,
                channel_id: row.channel_id,
                object_id: row.object_id,
                author_id: row.author_id,
                body: row.body,
                created_at: row.created_at,
                edited_at: row.edited_at,
            })
            .collect();
        Ok(Some(CanvasCommentThread {
            version,
            resolved,
            comments,
        }))
    }

    /// Every live object in `channel_id` that has comments `viewer` can see, with the state
    /// version it was read at. A comment by someone they block, deleted or not, is left out.
    pub async fn canvas_comment_summary(
        &self,
        viewer: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<(i64, Vec<CommentSummary>)> {
        let mut tx = self.begin_read().await?;
        let version = canvas_state_head(&mut tx, channel_id).await?;
        let rows = sqlx::query!(
            r#"SELECT c.object_id AS "object_id!: CanvasObjectId",
                      COUNT(*) AS "count!: i64",
                      EXISTS(SELECT 1 FROM canvas_comment_resolutions r
                             WHERE r.object_id = c.object_id) AS "resolved!: bool"
               FROM canvas_comments c
               JOIN canvas_objects o ON o.id = c.object_id
               WHERE c.channel_id = ? AND c.deleted_at IS NULL AND o.deleted_at IS NULL
                 AND NOT EXISTS (
                     SELECT 1 FROM user_blocks b
                     WHERE b.blocker_id = ? AND b.blocked_id = COALESCE(c.author_id,
                         (SELECT k.author_id FROM blocked_author_canvas_comments k
                          WHERE k.comment_id = c.id)))
               GROUP BY c.object_id ORDER BY MIN(c.id)"#,
            channel_id,
            viewer
        )
        .fetch_all(&mut *tx)
        .await?;
        tx.commit().await?;
        let summaries = rows
            .into_iter()
            .map(|row| CommentSummary {
                object_id: row.object_id,
                count: row.count,
                resolved: row.resolved,
            })
            .collect();
        Ok((version, summaries))
    }

    /// Adds a comment, idempotent by `id`: a replay returns the stored row and changes nothing.
    pub async fn create_canvas_comment(
        &self,
        (channel_id, object_id): (ChannelId, CanvasObjectId),
        (id, author_id): (CanvasCommentId, UserId),
        body: &str,
        mentions: &[UserId],
    ) -> Result<CommentWrite, CommentError> {
        let mut tx = self.begin_write().await?;
        if !live_object(&mut tx, channel_id, object_id).await? {
            return Err(CommentError::NotFound);
        }
        if let Some(existing) = load(&mut tx, id).await? {
            let same = existing.object_id == object_id
                && existing.channel_id == channel_id
                && existing.author_id == Some(author_id)
                && existing.body == body;
            if !same || !is_live(&mut tx, id).await? {
                return Err(CommentError::Conflict);
            }
            return Ok(CommentWrite {
                comment: existing,
                version: None,
                reopened: false,
            });
        }
        let held = sqlx::query_scalar!(
            r#"SELECT COUNT(*) AS "held!: i64" FROM canvas_comments
               WHERE object_id = ? AND deleted_at IS NULL"#,
            object_id
        )
        .fetch_one(&mut *tx)
        .await?;
        if held >= MAX_COMMENTS_PER_OBJECT {
            return Err(CommentError::Full);
        }
        let now = now_ms();
        sqlx::query!(
            "INSERT INTO canvas_comments (id, channel_id, object_id, author_id, body, created_at)
             VALUES (?, ?, ?, ?, ?, ?)",
            id,
            channel_id,
            object_id,
            author_id,
            body,
            now
        )
        .execute(&mut *tx)
        .await?;
        replace_mentions(&mut tx, id, mentions).await?;
        let reopened = sqlx::query!(
            "DELETE FROM canvas_comment_resolutions WHERE object_id = ?",
            object_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected()
            == 1;
        let version = next_canvas_state_version(&mut tx, channel_id).await?;
        let comment = load(&mut tx, id).await?.ok_or(CommentError::NotFound)?;
        tx.commit().await?;
        Ok(CommentWrite {
            comment,
            version: Some(version),
            reopened,
        })
    }

    /// Rewrites `actor_id`'s own comment; an identical body is a no-op replay.
    pub async fn edit_canvas_comment(
        &self,
        (channel_id, object_id, id): (ChannelId, CanvasObjectId, CanvasCommentId),
        actor_id: UserId,
        body: &str,
        mentions: &[UserId],
    ) -> Result<CommentWrite, CommentError> {
        let mut tx = self.begin_write().await?;
        let comment = live_comment(&mut tx, channel_id, object_id, id).await?;
        if comment.author_id != Some(actor_id) {
            return Err(CommentError::NotAuthorized);
        }
        if comment.body == body {
            return Ok(CommentWrite {
                comment,
                version: None,
                reopened: false,
            });
        }
        let now = now_ms();
        sqlx::query!(
            "UPDATE canvas_comments SET body = ?, edited_at = ? WHERE id = ?",
            body,
            now,
            id
        )
        .execute(&mut *tx)
        .await?;
        replace_mentions(&mut tx, id, mentions).await?;
        let version = next_canvas_state_version(&mut tx, channel_id).await?;
        let comment = load(&mut tx, id).await?.ok_or(CommentError::NotFound)?;
        tx.commit().await?;
        Ok(CommentWrite {
            comment,
            version: Some(version),
            reopened: false,
        })
    }

    /// Soft-deletes a comment: its author may, and so may anyone with `MANAGE_CANVAS`.
    pub async fn delete_canvas_comment(
        &self,
        (channel_id, object_id, id): (ChannelId, CanvasObjectId, CanvasCommentId),
        actor_id: UserId,
        may_moderate: bool,
    ) -> Result<CommentRemoval, CommentError> {
        let mut tx = self.begin_write().await?;
        if !live_object(&mut tx, channel_id, object_id).await? {
            return Err(CommentError::NotFound);
        }
        let Some(comment) = load(&mut tx, id).await? else {
            return Err(CommentError::NotFound);
        };
        if comment.object_id != object_id || comment.channel_id != channel_id {
            return Err(CommentError::NotFound);
        }
        if !is_live(&mut tx, id).await? {
            return Ok(CommentRemoval { version: None });
        }
        if !may_moderate && comment.author_id != Some(actor_id) {
            return Err(CommentError::NotAuthorized);
        }
        let now = now_ms();
        sqlx::query!(
            "UPDATE canvas_comments SET deleted_at = ? WHERE id = ?",
            now,
            id
        )
        .execute(&mut *tx)
        .await?;
        let version = next_canvas_state_version(&mut tx, channel_id).await?;
        tx.commit().await?;
        Ok(CommentRemoval {
            version: Some(version),
        })
    }

    /// Resolves or reopens an object's thread. `None` when nothing changed, so a repeat publishes nothing.
    pub async fn set_canvas_comments_resolved(
        &self,
        (channel_id, object_id): (ChannelId, CanvasObjectId),
        resolved: bool,
    ) -> Result<Option<i64>, CommentError> {
        let mut tx = self.begin_write().await?;
        if !live_object(&mut tx, channel_id, object_id).await? {
            return Err(CommentError::NotFound);
        }
        let changed = if resolved {
            let has_comments = sqlx::query_scalar!(
                r#"SELECT EXISTS(SELECT 1 FROM canvas_comments
                   WHERE object_id = ? AND deleted_at IS NULL) AS "hit!: bool""#,
                object_id
            )
            .fetch_one(&mut *tx)
            .await?;
            if !has_comments {
                return Err(CommentError::NotFound);
            }
            let now = now_ms();
            sqlx::query!(
                "INSERT INTO canvas_comment_resolutions (object_id, channel_id, resolved_at)
                 VALUES (?, ?, ?) ON CONFLICT (object_id) DO NOTHING",
                object_id,
                channel_id,
                now
            )
            .execute(&mut *tx)
            .await?
            .rows_affected()
        } else {
            sqlx::query!(
                "DELETE FROM canvas_comment_resolutions WHERE object_id = ?",
                object_id
            )
            .execute(&mut *tx)
            .await?
            .rows_affected()
        } == 1;
        let version = if changed {
            Some(next_canvas_state_version(&mut tx, channel_id).await?)
        } else {
            None
        };
        tx.commit().await?;
        Ok(version)
    }
}

async fn live_object(
    conn: &mut SqliteConnection,
    channel_id: ChannelId,
    object_id: CanvasObjectId,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT EXISTS(SELECT 1 FROM canvas_objects
           WHERE id = ? AND channel_id = ? AND deleted_at IS NULL) AS "hit!: bool""#,
        object_id,
        channel_id
    )
    .fetch_one(conn)
    .await
}

async fn is_resolved(
    conn: &mut SqliteConnection,
    object_id: CanvasObjectId,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT EXISTS(SELECT 1 FROM canvas_comment_resolutions WHERE object_id = ?) AS "hit!: bool""#,
        object_id
    )
    .fetch_one(conn)
    .await
}

async fn is_live(conn: &mut SqliteConnection, id: CanvasCommentId) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT EXISTS(SELECT 1 FROM canvas_comments WHERE id = ? AND deleted_at IS NULL) AS "hit!: bool""#,
        id
    )
    .fetch_one(conn)
    .await
}

async fn live_comment(
    tx: &mut Tx<'_>,
    channel_id: ChannelId,
    object_id: CanvasObjectId,
    id: CanvasCommentId,
) -> Result<CanvasComment, CommentError> {
    if !live_object(tx, channel_id, object_id).await? {
        return Err(CommentError::NotFound);
    }
    match load(tx, id).await? {
        Some(comment)
            if comment.object_id == object_id
                && comment.channel_id == channel_id
                && is_live(tx, id).await? =>
        {
            Ok(comment)
        }
        _ => Err(CommentError::NotFound),
    }
}

async fn load(
    conn: &mut SqliteConnection,
    id: CanvasCommentId,
) -> Result<Option<CanvasComment>, sqlx::Error> {
    let row = sqlx::query!(
        r#"SELECT channel_id AS "channel_id: ChannelId", object_id AS "object_id: CanvasObjectId",
                  author_id AS "author_id: UserId", body, created_at, edited_at
           FROM canvas_comments WHERE id = ?"#,
        id
    )
    .fetch_optional(&mut *conn)
    .await?;
    let Some(row) = row else {
        return Ok(None);
    };
    let mentions = sqlx::query_scalar!(
        r#"SELECT user_id AS "user_id: UserId" FROM canvas_comment_mentions
           WHERE comment_id = ? ORDER BY user_id"#,
        id
    )
    .fetch_all(conn)
    .await?;
    Ok(Some(CanvasComment {
        id,
        channel_id: row.channel_id,
        object_id: row.object_id,
        author_id: row.author_id,
        body: row.body,
        created_at: row.created_at,
        edited_at: row.edited_at,
        mentions,
    }))
}

async fn replace_mentions(
    conn: &mut SqliteConnection,
    id: CanvasCommentId,
    mentions: &[UserId],
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "DELETE FROM canvas_comment_mentions WHERE comment_id = ?",
        id
    )
    .execute(&mut *conn)
    .await?;
    for user in mentions {
        sqlx::query!(
            "INSERT OR IGNORE INTO canvas_comment_mentions (comment_id, user_id) VALUES (?, ?)",
            id,
            user
        )
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}
