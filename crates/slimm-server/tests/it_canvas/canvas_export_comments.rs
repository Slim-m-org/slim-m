// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Exporting a board carries its comment threads to the copies (decision 0146).

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::ids::{CanvasCommentId, ChannelId};

use crate::canvas_export::Rig;

#[tokio::test]
async fn live_threads_mentions_and_resolved_state_follow_the_objects_to_the_copy() {
    let rig = Rig::new().await;
    let open = rig.place("note", json!({ "text": "open" })).await;
    let resolved = rig.place("note", json!({ "text": "done" })).await;
    let (kept, gone) = (CanvasCommentId::generate(), CanvasCommentId::generate());
    for (id, object, body, deleted) in [
        (kept, open, "keep me", None),
        (gone, open, "deleted", Some(5_i64)),
        (CanvasCommentId::generate(), resolved, "fixed", None),
    ] {
        sqlx::query(
            "INSERT INTO canvas_comments (id, channel_id, object_id, author_id, body, created_at, deleted_at) \
             VALUES (?, ?, ?, ?, ?, 1, ?)",
        )
        .bind(id)
        .bind(rig.source)
        .bind(object)
        .bind(rig.admin)
        .bind(body)
        .bind(deleted)
        .execute(&rig.pool)
        .await
        .unwrap();
    }
    sqlx::query("INSERT INTO canvas_comment_mentions (comment_id, user_id) VALUES (?, ?)")
        .bind(kept)
        .bind(rig.admin)
        .execute(&rig.pool)
        .await
        .unwrap();
    sqlx::query("INSERT INTO canvas_comment_resolutions (object_id, channel_id, resolved_at) VALUES (?, ?, 9)")
        .bind(resolved)
        .bind(rig.source)
        .execute(&rig.pool)
        .await
        .unwrap();

    let id = ChannelId::generate();
    let (status, body) = rig.export(Rig::body(id, "copy")).await;

    assert_eq!(status, StatusCode::OK, "{body}");
    let threads = rig
        .scalar(
            "SELECT COUNT(*) FROM canvas_comments WHERE channel_id = ? AND deleted_at IS NULL",
            id,
        )
        .await;
    assert_eq!(threads, 2, "the deleted comment stays behind");
    let on_copies = rig
        .scalar(
            "SELECT COUNT(*) FROM canvas_comments c JOIN canvas_objects o ON o.id = c.object_id \
             WHERE c.channel_id = ? AND o.channel_id = c.channel_id",
            id,
        )
        .await;
    assert_eq!(
        on_copies, 2,
        "each thread hangs off a copy in the new channel"
    );
    let mentions = rig
        .scalar(
            "SELECT COUNT(*) FROM canvas_comment_mentions m JOIN canvas_comments c ON c.id = m.comment_id \
             WHERE c.channel_id = ?",
            id,
        )
        .await;
    assert_eq!(mentions, 1);
    let resolutions = rig
        .scalar(
            "SELECT COUNT(*) FROM canvas_comment_resolutions WHERE channel_id = ?",
            id,
        )
        .await;
    assert_eq!(resolutions, 1);
    let source = rig
        .scalar(
            "SELECT COUNT(*) FROM canvas_comments WHERE channel_id = ?",
            rig.source,
        )
        .await;
    assert_eq!(source, 3, "the source's threads are untouched");
}
