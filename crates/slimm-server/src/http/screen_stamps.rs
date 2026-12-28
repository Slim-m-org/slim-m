// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stamps on a shared screen (decision 0121): an emoji or a picture a viewer places on
//! someone's share, relayed like any other screen mark, and the sharer's list of pictures.
//!
//! A REST route rather than a socket frame, like a soundboard play: it needs the call
//! roster, the attachment rules and a refusal the sender can see.

use std::sync::Arc;
use std::time::Instant;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::Serialize;

use super::AppState;
use super::canvas::canvas_write::ensure_may_mark_screen;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, SCREEN_STAMP};
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use crate::hub::{
    CanvasEvent, Event, ScreenAnnotationEvent, ScreenAnnotationKind, Stamp, StampContent,
};
use crate::ids::{ChannelId, UserId};
use crate::media::{self, ImageHeader};
use crate::permissions::Permissions;
use crate::store::{NewScreenStamp, SCREEN_STAMP_TTL_MS, ScreenStamp, StampInsert, now_ms};
use crate::voice::VoiceError;
use stamp_checks::{Checked, Content, StampRequest, check, custom_emoji_id};

pub(in crate::http) mod stamp_access;
mod stamp_checks;

const BODY_LIMIT: usize = 2 * 1024;

/// The largest picture a stamp may show.
const MAX_STAMP_PICTURE_BYTES: i64 = 8 * 1024 * 1024;

/// The largest GIF an in-app tile animates; a bigger one shows its still frame.
pub(in crate::http) const STAMP_ANIMATED_BYTES: i64 = 4 * 1024 * 1024;

/// The longest GIF canvas side a tile animates, since every frame decodes at the full canvas.
pub(in crate::http) const STAMP_ANIMATED_SIDE: u32 = 1024;

const NOT_A_PICTURE: &str = "a stamp must be a PNG, JPEG, GIF or WebP picture";

/// The picture types a stamp may show, as upload sniffing names them.
const STAMP_PICTURE_TYPES: [&str; 4] = ["image/png", "image/jpeg", "image/gif", "image/webp"];

/// Most pictures the sharer's list shows of one sender; a report still takes all of them.
const PICTURES_OF_ONE_LIMIT: i64 = 100;

const NOT_TAKING: &str = "Their screen is not taking stamps right now";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/voice/screen-stamps", post(place))
        .route("/voice/screen-stamps/received", get(received))
        .route(
            "/voice/screen-stamps/received/{sender_id}",
            get(received_from),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// Places a stamp on `target_user_id`'s shared screen, in the order decision 0121 lists.
///
/// A block relays nothing and still answers 204, as a reused id does, and the sender never
/// hears its own stamp, so neither the answer nor the relay tells a block from a delivery.
async fn place(
    AuthedLimited(ctx): AuthedLimited<SCREEN_STAMP>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<StampRequest>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let stamp = check(req).map_err(ApiError::BadRequest)?;
    if let Content::Emoji(key) = &stamp.content {
        super::bot_emoji::require_usable(&state, ctx.user_id, (key, None)).await?;
    }
    if let Content::Emoji(key) = &stamp.content
        && let Some(emoji_id) = custom_emoji_id(key)
        && state.store.custom_emoji_sha256(emoji_id).await?.is_none()
    {
        return Err(ApiError::BadRequest("that custom emoji does not exist"));
    }
    let permissions = ensure_may_mark_screen(&state, ctx.user_id, channel_id).await?;
    let picture = matches!(stamp.content, Content::Picture(_));
    if picture {
        new_account::ask(&state, ctx.user_id, Act::Attach).await?;
    }
    if picture && !permissions.contains(Permissions::ATTACH_FILES) {
        return Err(ApiError::Forbidden);
    }
    if stamp.target == ctx.user_id {
        return Err(ApiError::BadRequest("you cannot stamp your own screen"));
    }
    let audience = sharing_call_audience(&state, channel_id, ctx.user_id, stamp.target).await?;
    let now = Instant::now();
    if !state
        .hub
        .screen_consent()
        .live_for_stamps(channel_id, stamp.target, now)
    {
        return Err(ApiError::Conflict(NOT_TAKING));
    }
    // After the call checks, so a sender in no call cannot make the server read a large GIF.
    let content = match &stamp.content {
        Content::Emoji(key) => StampContent::Emoji(key.clone()),
        Content::Picture(sha256) => StampContent::Picture {
            attachment: media::to_hex(sha256),
            animated: usable_picture(&state, ctx.user_id, sha256).await?,
        },
    };
    if state.store.has_blocked(stamp.target, ctx.user_id).await? {
        return Ok(StatusCode::NO_CONTENT);
    }
    if !record(&state, channel_id, ctx.user_id, &stamp).await? {
        return Ok(StatusCode::NO_CONTENT);
    }
    let event = relayed(channel_id, ctx.user_id, &stamp, content, audience);
    state
        .hub
        .publish(Event::Canvas(CanvasEvent::ScreenAnnotation(Arc::new(
            event,
        ))));
    Ok(StatusCode::NO_CONTENT)
}

/// Whether a picture may go on a screen, and whether a tile should animate it.
///
/// The sender must be able to use the attachment by the rule a message uses; anyone else
/// gets the fetch route's 404.
async fn usable_picture(state: &AppState, sender: UserId, sha256: &[u8]) -> Result<bool, ApiError> {
    let missing = ApiError::NotFound("attachment not found");
    if !state.store.can_fetch_attachment(sender, sha256).await? {
        return Err(missing);
    }
    let meta = state
        .store
        .attachment_summary(sha256)
        .await?
        .ok_or(missing)?;
    if !STAMP_PICTURE_TYPES.contains(&meta.content_type.as_str()) {
        return Err(ApiError::BadRequest(NOT_A_PICTURE));
    }
    if meta.size > MAX_STAMP_PICTURE_BYTES {
        return Err(ApiError::BadRequest(
            "a stamp picture must be at most 8 MiB",
        ));
    }
    let header = stillable_header(state, sha256).await?;
    Ok(meta.content_type == "image/gif"
        && meta.size <= STAMP_ANIMATED_BYTES
        && header.width.max(header.height) <= STAMP_ANIMATED_SIDE)
}

/// The picture's header, read the way its still is planned, so every stamp has a still the
/// server derives rather than an original of any pixel size.
async fn stillable_header(state: &AppState, sha256: &[u8]) -> Result<ImageHeader, ApiError> {
    let original = state.media.attachment_blob(&media::to_hex(sha256));
    let header = state
        .media
        .previews()
        .header_for(&original)
        .await
        .filter(|header| header.width > 0 && header.height > 0)
        .ok_or(ApiError::BadRequest(NOT_A_PICTURE))?;
    if header.content_type == "image/gif" && media::gif_file(&original).await.is_none() {
        return Err(ApiError::BadRequest(
            "a stamped GIF must keep every frame inside its picture",
        ));
    }
    if u64::from(header.width) * u64::from(header.height) > media::MAX_IMAGE_PIXELS {
        return Err(ApiError::BadRequest(
            "a stamp picture must be at most 40 megapixels",
        ));
    }
    Ok(header)
}

/// Everyone else in this channel's call, who the stamp goes to, once both people are in it and the target is sharing a screen there.
///
/// Never the sender, whose client already shows the stamp, so a block that relays nothing looks the same to them.
async fn sharing_call_audience(
    state: &AppState,
    channel_id: ChannelId,
    sender: UserId,
    target: UserId,
) -> Result<Vec<UserId>, ApiError> {
    let present = match state.voice.list_participants_shared(channel_id).await {
        Ok(list) => list,
        Err(VoiceError::Unavailable) => {
            return Err(ApiError::NotConfigured(
                "this server has no voice configured",
            ));
        }
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not list a call's participants for a screen stamp");
            return Err(ApiError::Unavailable);
        }
    };
    if !present.iter().any(|p| p.user_id == sender) {
        return Err(ApiError::ForbiddenBecause("Join the call to stamp"));
    }
    if !present
        .iter()
        .any(|p| p.user_id == target && p.is_sharing_screen)
    {
        return Err(ApiError::Conflict(NOT_TAKING));
    }
    let mut audience: Vec<UserId> = present
        .into_iter()
        .map(|p| p.user_id)
        .filter(|user| *user != sender)
        .collect();
    audience.sort_unstable();
    audience.dedup();
    Ok(audience)
}

/// Stores a picture stamp; false when this id already names a stored stamp, so nothing relays.
///
/// Not a refusal, since a blocked sender's reused id never reaches this; an emoji stores nothing.
async fn record(
    state: &AppState,
    channel_id: ChannelId,
    sender: UserId,
    stamp: &Checked,
) -> Result<bool, ApiError> {
    let Content::Picture(sha256) = &stamp.content else {
        return Ok(state.store.screen_stamp(stamp.id).await?.is_none());
    };
    let new = NewScreenStamp {
        id: stamp.id,
        channel_id,
        sender_id: sender,
        target_id: stamp.target,
        sha256,
    };
    match state.store.insert_screen_stamp(&new).await? {
        StampInsert::Fresh => Ok(true),
        StampInsert::Replay | StampInsert::Conflict => Ok(false),
        StampInsert::Gone => Err(ApiError::NotFound("attachment not found")),
    }
}

fn relayed(
    channel_id: ChannelId,
    sender: UserId,
    stamp: &Checked,
    content: StampContent,
    audience: Vec<UserId>,
) -> ScreenAnnotationEvent {
    ScreenAnnotationEvent {
        channel_id,
        user_id: sender,
        target_user_id: stamp.target,
        kind: ScreenAnnotationKind::Stamp,
        annotation_id: Some(stamp.id),
        points: vec![stamp.centre.0, stamp.centre.1],
        color: None,
        text: None,
        ended: true,
        allowed: false,
        aspect: None,
        audience,
        stamp: Some(Stamp {
            size: stamp.size,
            content,
        }),
        stamps: false,
    }
}

#[derive(Serialize)]
struct ReceivedStampDto {
    id: String,
    channel_id: String,
    sender_id: String,
    attachment_id: String,
    created_at: i64,
    reported: bool,
}

impl From<ScreenStamp> for ReceivedStampDto {
    fn from(stamp: ScreenStamp) -> Self {
        Self {
            id: stamp.id.to_string(),
            channel_id: stamp.channel_id.to_string(),
            sender_id: stamp.sender_id.to_string(),
            attachment_id: media::to_hex(&stamp.sha256),
            created_at: stamp.created_at,
            reported: stamp.report_id.is_some(),
        }
    }
}

#[derive(Serialize)]
struct ReceivedStamps {
    stamps: Vec<ReceivedStampDto>,
}

#[derive(Serialize)]
struct StampSenderDto {
    sender_id: String,
    count: i64,
    reported: bool,
    latest: ReceivedStampDto,
}

#[derive(Serialize)]
struct StampSenders {
    senders: Vec<StampSenderDto>,
}

/// Everyone who stamped a picture on the caller's screen in the last day, by their latest one,
/// those not yet reported first.
async fn received(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<StampSenders>, ApiError> {
    let since = now_ms() - SCREEN_STAMP_TTL_MS;
    let senders = state.store.screen_stamp_senders(ctx.user_id, since).await?;
    Ok(Json(StampSenders {
        senders: senders
            .into_iter()
            .map(|sender| StampSenderDto {
                sender_id: sender.latest.sender_id.to_string(),
                count: sender.sent,
                reported: sender.unreported == 0,
                latest: sender.latest.into(),
            })
            .collect(),
    }))
}

/// The pictures one person stamped on the caller's screen in the last day, newest first.
async fn received_from(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(sender_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<ReceivedStamps>, ApiError> {
    let sender = UserId(parse_uuid(&sender_id)?);
    let since = now_ms() - SCREEN_STAMP_TTL_MS;
    let stamps = state
        .store
        .screen_stamps_from(ctx.user_id, sender, since, PICTURES_OF_ONE_LIMIT)
        .await?;
    Ok(Json(ReceivedStamps {
        stamps: stamps.into_iter().map(ReceivedStampDto::from).collect(),
    }))
}
