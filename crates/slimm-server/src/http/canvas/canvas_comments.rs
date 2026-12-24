// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Comment threads pinned to canvas objects (decision 0146): one flat thread per object, a
//! resolved flag on it, and a mention in a comment resolved the way a message's is.
//!
//! Reading needs `VIEW_CHANNEL`; writing is the draw gate, and a moderator (`MANAGE_CANVAS`)
//! may delete any comment. Writes publish [`CanvasEvent::CommentChanged`] only when they changed
//! something, so a retry after a lost response fans nothing out twice.

use std::sync::Arc;

use axum::Router;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::middleware::from_fn;
use axum::routing::{get, post, put};
use serde::{Deserialize, Serialize};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, CANVAS, Json};
use super::super::messages::{parse_uuid, validate_content};
use super::super::post_commit::run_to_completion;
use super::canvas_write::{canvas_read_access, ensure_may_draw};
use crate::hub::{CanvasEvent, CommentChange, Event};
use crate::ids::{CanvasCommentId, CanvasObjectId, ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{CanvasComment, CommentError};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/canvas/comment-counts", get(counts))
        .route(
            "/channels/{channel_id}/canvas/objects/{object_id}/comments",
            get(list).merge(post(create).layer(from_fn(run_to_completion))),
        )
        .route(
            "/channels/{channel_id}/canvas/objects/{object_id}/comments/{comment_id}",
            axum::routing::patch(edit)
                .delete(remove)
                .layer(from_fn(run_to_completion)),
        )
        .route(
            "/channels/{channel_id}/canvas/objects/{object_id}/comment-resolution",
            put(resolve)
                .delete(reopen)
                .layer(from_fn(run_to_completion)),
        )
}

/// One comment on the wire, in a read and in a live frame.
#[derive(Serialize)]
pub(in crate::http) struct CanvasCommentDto {
    id: String,
    channel_id: String,
    object_id: String,
    /// Null once the author's account is gone.
    author_id: Option<String>,
    body: String,
    created_at: i64,
    /// Null until the body is edited.
    edited_at: Option<i64>,
    /// Members the body mentions, after the view and block rules.
    mentions: Vec<String>,
}

impl From<&CanvasComment> for CanvasCommentDto {
    fn from(comment: &CanvasComment) -> Self {
        Self {
            id: comment.id.to_string(),
            channel_id: comment.channel_id.to_string(),
            object_id: comment.object_id.to_string(),
            author_id: comment.author_id.map(|id| id.to_string()),
            body: comment.body.clone(),
            created_at: comment.created_at,
            edited_at: comment.edited_at,
            mentions: comment.mentions.iter().map(ToString::to_string).collect(),
        }
    }
}

#[derive(Serialize)]
struct ThreadDto {
    comments: Vec<CanvasCommentDto>,
    resolved: bool,
    /// The state version the thread was read at; see `canvas_state_version`.
    version: i64,
}

#[derive(Serialize)]
struct CountDto {
    object_id: String,
    count: i64,
    resolved: bool,
}

#[derive(Serialize)]
struct CountsDto {
    objects: Vec<CountDto>,
    /// The state version the counts were read at.
    version: i64,
}

#[derive(Deserialize)]
struct CreateParams {
    id: String,
    body: String,
}

#[derive(Deserialize)]
struct EditParams {
    body: String,
}

fn comment_error(err: CommentError) -> ApiError {
    match err {
        CommentError::NotFound => ApiError::NotFound("that id is not in this channel"),
        CommentError::NotAuthorized => ApiError::Forbidden,
        CommentError::Conflict => ApiError::Conflict("that comment id is already in use"),
        CommentError::Full => ApiError::Conflict("this object has too many comments"),
        CommentError::Internal(err) => err.into(),
    }
}

fn ids(channel_id: &str, object_id: &str) -> Result<(ChannelId, CanvasObjectId), ApiError> {
    Ok((
        ChannelId(parse_uuid(channel_id)?),
        CanvasObjectId(parse_uuid(object_id)?),
    ))
}

/// `GET /channels/{channel_id}/canvas/comment-counts`.
async fn counts(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<CountsDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    canvas_read_access(&state, ctx.user_id, channel_id).await?;
    let (version, summaries) = state
        .store
        .canvas_comment_summary(ctx.user_id, channel_id)
        .await?;
    Ok(Json(CountsDto {
        objects: summaries
            .into_iter()
            .map(|s| CountDto {
                object_id: s.object_id.to_string(),
                count: s.count,
                resolved: s.resolved,
            })
            .collect(),
        version,
    }))
}

/// `GET .../canvas/objects/{object_id}/comments`.
async fn list(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path((channel_id, object_id)): Path<(String, String)>,
    State(state): State<AppState>,
) -> Result<Json<ThreadDto>, ApiError> {
    let (channel_id, object_id) = ids(&channel_id, &object_id)?;
    canvas_read_access(&state, ctx.user_id, channel_id).await?;
    let mut thread = state
        .store
        .list_canvas_comments(channel_id, object_id)
        .await?
        .ok_or(ApiError::NotFound("that id is not in this channel"))?;
    state
        .store
        .restore_blocked_comment_authors(ctx.user_id, &mut thread.comments)
        .await?;
    Ok(Json(ThreadDto {
        comments: thread.comments.iter().map(CanvasCommentDto::from).collect(),
        resolved: thread.resolved,
        version: thread.version,
    }))
}

/// `POST .../canvas/objects/{object_id}/comments`, idempotent by `id`.
async fn create(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path((channel_id, object_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(params): Json<CreateParams>,
) -> Result<(StatusCode, Json<CanvasCommentDto>), ApiError> {
    let (channel_id, object_id) = ids(&channel_id, &object_id)?;
    let id = CanvasCommentId(parse_uuid(&params.id)?);
    ensure_may_draw(&state, ctx.user_id, channel_id).await?;
    let body = validate_content(&params.body, false)?;
    let mentions = mentions_of(&state, channel_id, ctx.user_id, &body).await?;
    let write = state
        .store
        .create_canvas_comment((channel_id, object_id), (id, ctx.user_id), &body, &mentions)
        .await
        .map_err(comment_error)?;
    // No await between the commit and this call; see `ws::permission_cache`.
    let dto = CanvasCommentDto::from(&write.comment);
    if let Some(version) = write.version {
        let change = CommentChange::Created {
            comment: Arc::new(write.comment),
            reopened: write.reopened,
        };
        publish(&state, channel_id, object_id, change, version);
    }
    Ok((StatusCode::CREATED, Json(dto)))
}

/// `PATCH .../canvas/objects/{object_id}/comments/{comment_id}`: the author rewrites the body.
async fn edit(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path((channel_id, object_id, comment_id)): Path<(String, String, String)>,
    State(state): State<AppState>,
    Json(params): Json<EditParams>,
) -> Result<Json<CanvasCommentDto>, ApiError> {
    let (channel_id, object_id) = ids(&channel_id, &object_id)?;
    let id = CanvasCommentId(parse_uuid(&comment_id)?);
    ensure_may_draw(&state, ctx.user_id, channel_id).await?;
    let body = validate_content(&params.body, false)?;
    let mentions = mentions_of(&state, channel_id, ctx.user_id, &body).await?;
    let write = state
        .store
        .edit_canvas_comment((channel_id, object_id, id), ctx.user_id, &body, &mentions)
        .await
        .map_err(comment_error)?;
    let dto = CanvasCommentDto::from(&write.comment);
    if let Some(version) = write.version {
        let comment = Arc::new(write.comment);
        publish(
            &state,
            channel_id,
            object_id,
            CommentChange::Edited(comment),
            version,
        );
    }
    Ok(Json(dto))
}

/// `DELETE .../canvas/objects/{object_id}/comments/{comment_id}`: the author, or a canvas moderator.
async fn remove(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path((channel_id, object_id, comment_id)): Path<(String, String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let (channel_id, object_id) = ids(&channel_id, &object_id)?;
    let id = CanvasCommentId(parse_uuid(&comment_id)?);
    let permissions = ensure_may_draw(&state, ctx.user_id, channel_id).await?;
    let removal = state
        .store
        .delete_canvas_comment(
            (channel_id, object_id, id),
            ctx.user_id,
            permissions.contains(Permissions::MANAGE_CANVAS),
        )
        .await
        .map_err(comment_error)?;
    if let Some(version) = removal.version {
        publish(
            &state,
            channel_id,
            object_id,
            CommentChange::Deleted(id),
            version,
        );
    }
    Ok(StatusCode::NO_CONTENT)
}

/// `PUT .../canvas/objects/{object_id}/comment-resolution`.
async fn resolve(
    auth: AuthedLimited<CANVAS>,
    path: Path<(String, String)>,
    state: State<AppState>,
) -> Result<StatusCode, ApiError> {
    set_resolved(auth, path, state, true).await
}

/// `DELETE .../canvas/objects/{object_id}/comment-resolution`.
async fn reopen(
    auth: AuthedLimited<CANVAS>,
    path: Path<(String, String)>,
    state: State<AppState>,
) -> Result<StatusCode, ApiError> {
    set_resolved(auth, path, state, false).await
}

async fn set_resolved(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path((channel_id, object_id)): Path<(String, String)>,
    State(state): State<AppState>,
    resolved: bool,
) -> Result<StatusCode, ApiError> {
    let (channel_id, object_id) = ids(&channel_id, &object_id)?;
    ensure_may_draw(&state, ctx.user_id, channel_id).await?;
    let version = state
        .store
        .set_canvas_comments_resolved((channel_id, object_id), resolved)
        .await
        .map_err(comment_error)?;
    if let Some(version) = version {
        publish(
            &state,
            channel_id,
            object_id,
            CommentChange::Resolved(resolved),
            version,
        );
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Who `body` mentions among those who can see the channel and have not blocked the author.
async fn mentions_of(
    state: &AppState,
    channel_id: ChannelId,
    author: UserId,
    body: &str,
) -> Result<Vec<UserId>, ApiError> {
    Ok(crate::mentions::mentioned_viewers(
        &state.store,
        channel_id,
        author,
        body,
        &state.hub.presence(),
    )
    .await?)
}

fn publish(
    state: &AppState,
    channel_id: ChannelId,
    object_id: CanvasObjectId,
    change: CommentChange,
    version: i64,
) {
    state
        .hub
        .publish(Event::Canvas(CanvasEvent::CommentChanged {
            channel_id,
            object_id,
            change,
            version,
        }));
}
