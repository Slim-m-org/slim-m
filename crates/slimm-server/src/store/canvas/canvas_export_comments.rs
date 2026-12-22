// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copies the live comment threads of exported objects onto their copies (decision 0146).

use crate::ids::{CanvasCommentId, ChannelId, UserId};

#[derive(sqlx::FromRow)]
struct SourceComment {
    id: CanvasCommentId,
    new_object: crate::ids::CanvasObjectId,
    author_id: Option<UserId>,
    body: String,
    created_at: i64,
    edited_at: Option<i64>,
}

/// Copies each live comment, its mentions and each resolved thread through `canvas_export_map`.
///
/// Nothing is published or notified: the copy is a new board that nobody has seen yet.
pub(super) async fn copy_comments(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    target: ChannelId,
) -> Result<(), sqlx::Error> {
    let comments: Vec<SourceComment> = sqlx::query_as(
        "SELECT c.id, m.new_id AS new_object, c.author_id, c.body, c.created_at, c.edited_at \
         FROM canvas_comments c JOIN canvas_export_map m ON m.old_id = c.object_id \
         WHERE c.deleted_at IS NULL ORDER BY c.id",
    )
    .fetch_all(&mut **tx)
    .await?;
    for comment in comments {
        let copy = CanvasCommentId::generate();
        sqlx::query(
            "INSERT INTO canvas_comments \
             (id, channel_id, object_id, author_id, body, created_at, edited_at) \
             VALUES (?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(copy)
        .bind(target)
        .bind(comment.new_object)
        .bind(comment.author_id)
        .bind(&comment.body)
        .bind(comment.created_at)
        .bind(comment.edited_at)
        .execute(&mut **tx)
        .await?;
        sqlx::query(
            "INSERT INTO canvas_comment_mentions (comment_id, user_id) \
             SELECT ?, user_id FROM canvas_comment_mentions WHERE comment_id = ?",
        )
        .bind(copy)
        .bind(comment.id)
        .execute(&mut **tx)
        .await?;
    }
    sqlx::query(
        "INSERT INTO canvas_comment_resolutions (object_id, channel_id, resolved_at) \
         SELECT m.new_id, ?, r.resolved_at FROM canvas_comment_resolutions r \
         JOIN canvas_export_map m ON m.old_id = r.object_id",
    )
    .bind(target)
    .execute(&mut **tx)
    .await?;
    Ok(())
}
