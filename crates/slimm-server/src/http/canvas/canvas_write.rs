// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing one object on a channel's canvas.
//!
//! A sibling of [`super`] rather than part of it, so neither file
//! carries both halves of the surface past the review budget.
//!
//! This is the first caller of the direct timeout check `store::timeouts`
//! promised. `TIMEOUT_DENY` deliberately spares `USE_CANVAS`, which a
//! timed-out member still needs to erase their own ink, so the write path asks
//! about the timeout itself. A timed-out member keeps seeing the canvas and
//! cannot add to it.
//!
//! Three ceilings apply and each bounds a different thing: `MAX_PROPS_BYTES`
//! bounds one object, [`crate::store::MAX_OBJECT_EXTENT`] bounds the area one
//! object claims, and [`crate::store::MAX_OBJECTS_PER_CHANNEL`] bounds the
//! canvas.
//!
//! [`PlaceError::Removed`] exists because `super::canvas_ops_write` gave this
//! surface a removal path: replaying the id of an object a moderator erased
//! is now a distinct 409 from `IdConflict`, since an honest retry racing an
//! erase deserves a truthful answer, not "id taken".
//!
//! What the server does not validate is the inside of `props`, with one
//! exception: an `image` object's `props.attachment` is read, because it is
//! the one field this route needs to authorize - the same `may_link` check a
//! message's attachment already passes through, so pasting bytes onto a
//! canvas can grant no wider a reach than sending them ever could. Every
//! other field, and every field of every other kind, stays opaque the way the
//! read's degrade-to-`{}` already assumes; a schema per kind would make the
//! "kind-specific, opaque" column a lie. The residual is that an object whose
//! points (or, for an image, declared box) run past what it claims paints
//! outside it and vanishes when the box leaves the viewport - a rendering
//! artifact produced by somebody already authorized to draw, not a privilege
//! escape.
//!
//! One thing to know before slice three: a timed-out member cannot mint a
//! LiveKit token at all (`TIMEOUT_DENY` removes `CONNECT`), which is the only
//! reason ephemeral ink over the SFU data channel is not already a way around
//! this - `can_publish_data` is derived from `USE_CANVAS`, which the mask
//! spares.

use std::sync::Arc;

use axum::extract::{Path, State};
use serde::Deserialize;
use serde_json::Value;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, CANVAS, Json};
use super::super::messages::parse_uuid;
use super::super::new_account::{self, Act};
use super::CanvasObjectDto;
use crate::hub::{CanvasEvent, Event};
use crate::ids::{CanvasObjectId, ChannelId};
use crate::media;
use crate::permissions::Permissions;
use crate::store::{MODULE_TILE_KIND, ModuleTileRef, PlaceError};

/// Largest serialized `props` one object may carry.
///
/// Sized against the broadcast ring rather than against any one drawing: an
/// event carries the whole row, `Event` is `Clone`, and the hub buffers 1024
/// of them, so this is what stops a canvas burst from costing more resident
/// memory than the whole process budget. A stroke is split by the client on
/// this byte budget, not on a point count.
pub(in crate::http) const MAX_PROPS_BYTES: usize = crate::canvas_text::MAX_PROPS_BYTES;

/// The whole request body, which is `props` plus a small fixed envelope.
pub(in crate::http) const MAX_BODY_BYTES: usize = 8 * 1024;

/// Object kinds this server accepts.
///
/// An allowlist rather than the free text the store takes: `kind` decides how
/// every client renders a row, and an unknown one is a row nobody can draw and
/// nobody can remove. Per decision 0004 there is no `window` kind: a window is
/// a behaviour of an object, not an object. `note` and `shape` are the other
/// two tools decision 0004 names for the dock; neither needs a validation
/// exception the way `image` does, since neither carries a field this route
/// authorizes against - a note's text and a shape's own primitive both stay
/// inside the opaque `props` every other kind's fields already do. `emoji` is a
/// board stamp (decision 0121), and its `props.emoji` is the second field read here.
/// `module` is a module's tile, and its `props.module_id` and `props.tile` are authorized at place.
/// `frame` is a titled box that holds other objects (decision 0145).
pub(super) const KINDS: [&str; 9] = [
    "stroke",
    "image",
    "note",
    "shape",
    "text",
    "emoji",
    MODULE_TILE_KIND,
    "edge",
    "frame",
];

/// The only kind-specific field this server reads out of an otherwise opaque
/// `props`: which attachment an `image` object names. A raw sha256, not a hex
/// string parsed lazily inside the store, so a malformed reference is a 400
/// naming the field rather than an internal error surfacing from a query.
fn image_attachment(props: &Value) -> Result<Vec<u8>, ApiError> {
    let raw = props
        .get("attachment")
        .and_then(Value::as_str)
        .ok_or(ApiError::BadRequest(
            "an image object needs props.attachment",
        ))?;
    media::from_hex(raw)
        .filter(|bytes| bytes.len() == 32)
        .ok_or(ApiError::BadRequest(
            "props.attachment is not a valid attachment id",
        ))
}

/// An `emoji` object's `props.emoji`, which must be a reaction key so it cannot carry free text.
fn check_emoji_key(props: &Value) -> Result<(), ApiError> {
    props
        .get("emoji")
        .and_then(Value::as_str)
        .filter(|key| super::super::reaction_emoji::is_reaction(key))
        .map(|_| ())
        .ok_or(ApiError::BadRequest("an emoji object needs props.emoji"))
}

#[derive(Deserialize)]
pub(in crate::http) struct PlaceParams {
    /// Client-generated UUIDv7, and the idempotency key.
    pub(super) id: String,
    kind: String,
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    props: Value,
}

/// A place request that has passed every check that needs no store.
pub(super) struct ValidatedPlace {
    kind: String,
    bounds: (f64, f64, f64, f64),
    pub(super) props: String,
    pub(super) attachment: Option<Vec<u8>>,
    /// What a `module` object names, which the place route authorizes before it writes.
    pub(super) module_tile: Option<ModuleTileRef>,
}

impl ValidatedPlace {
    pub(super) fn request(&self) -> crate::store::PlaceRequest<'_> {
        crate::store::PlaceRequest {
            kind: &self.kind,
            bounds: self.bounds,
            props: &self.props,
            attachment: self.attachment.as_deref(),
        }
    }
}

/// The kind, props and attachment checks one place and every object of a batch share.
pub(super) fn validate_place(params: PlaceParams) -> Result<ValidatedPlace, ApiError> {
    if !KINDS.contains(&params.kind.as_str()) {
        return Err(ApiError::BadRequest("unknown canvas object kind"));
    }
    if !params.props.is_object() {
        return Err(ApiError::BadRequest("canvas props must be an object"));
    }
    let props = serde_json::to_string(&params.props).map_err(|_| ApiError::Internal)?;
    if props.len() > MAX_PROPS_BYTES {
        return Err(ApiError::BadRequest("canvas props are too large"));
    }
    if params.kind == "text" {
        crate::canvas_text::check_text_props(&params.props).map_err(ApiError::BadRequest)?;
    }
    if params.kind == "note" {
        crate::canvas_text::check_prose_text(&params.props).map_err(ApiError::BadRequest)?;
        crate::canvas_text::check_note_props(&params.props).map_err(ApiError::BadRequest)?;
    }
    if params.kind == "emoji" {
        check_emoji_key(&params.props)?;
    }
    if params.kind == "frame" {
        crate::canvas_frame::check_frame_props(&params.props).map_err(ApiError::BadRequest)?;
    }
    crate::canvas_frame::frame_of(&params.props).map_err(ApiError::BadRequest)?;
    // The server derives an edge's box from its ends, so the placeholder only has to be valid.
    let bounds = if params.kind == "edge" {
        crate::canvas_edge::check_edge_props(&params.props).map_err(ApiError::BadRequest)?;
        crate::canvas_edge::check_ends_on_board(&params.props, None)
            .map_err(ApiError::BadRequest)?;
        (0.0, 0.0, 0.0, 0.0)
    } else {
        (params.x, params.y, params.w, params.h)
    };
    let attachment = if params.kind == "image" {
        Some(image_attachment(&params.props)?)
    } else {
        None
    };
    let module_tile = if params.kind == MODULE_TILE_KIND {
        Some(
            ModuleTileRef::from_props(&params.props).ok_or(ApiError::BadRequest(
                "a module tile needs props.module_id and props.tile",
            ))?,
        )
    } else {
        None
    };
    Ok(ValidatedPlace {
        kind: params.kind,
        bounds,
        props,
        attachment,
        module_tile,
    })
}

/// What a refused place answers with.
pub(super) fn place_error_api(error: PlaceError) -> ApiError {
    match error {
        PlaceError::OutOfBounds => {
            ApiError::BadRequest("the object is outside the world or too large")
        }
        PlaceError::OutsideBoard => ApiError::BadRequest(crate::store::OUTSIDE_BOARD),
        PlaceError::ChannelFull => ApiError::Conflict("this canvas is full"),
        PlaceError::IdConflict => ApiError::Conflict("canvas object id already used"),
        PlaceError::Removed => ApiError::Conflict("that object was removed"),
        PlaceError::AttachmentNotFound => {
            ApiError::BadRequest("attachment not found; upload it first")
        }
        PlaceError::NotAPicture => {
            ApiError::BadRequest("an image object must name a picture attachment")
        }
        PlaceError::EdgeEndMissing => ApiError::NotFound("that id is not in this channel"),
        PlaceError::EdgeEndNotAttachable => {
            ApiError::BadRequest("a connection cannot attach to that kind of object")
        }
        PlaceError::EdgeLimit => ApiError::Conflict("that object has too many connections"),
        PlaceError::FrameMissing => ApiError::NotFound("that id is not a frame in this channel"),
        PlaceError::FrameRefused(message) => ApiError::BadRequest(message),
        PlaceError::Internal(err) => err.into(),
    }
}

/// The refusal every board route gives a channel whose board is off (decision 0139).
///
/// 403, not 409, so a shipped client's board read stops at "not available" instead of retrying.
pub(in crate::http) fn canvas_off() -> ApiError {
    ApiError::Coded {
        status: axum::http::StatusCode::FORBIDDEN,
        message: "the canvas is off in this channel",
        code: "canvas_off",
    }
}

/// Refuses a channel with no open board; run after the view check so a hidden channel answers the plain 403.
async fn require_open_surface(state: &AppState, channel_id: ChannelId) -> Result<(), ApiError> {
    match state.store.channel_canvas_open(channel_id).await? {
        true => Ok(()),
        false => Err(canvas_off()),
    }
}

/// The caller's permissions in this channel when they can see it and its board is open, else the refusal: reading
/// needs only `VIEW_CHANNEL`, so a member without `USE_CANVAS` spectates (decision 0127).
pub(super) async fn canvas_read_access(
    state: &AppState,
    user_id: crate::ids::UserId,
    channel_id: ChannelId,
) -> Result<Permissions, ApiError> {
    let permissions = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    require_open_surface(state, channel_id).await?;
    Ok(permissions)
}

/// The caller's permissions in this channel when they hold the view and draw bits on an open board, else the refusal.
///
/// One per-channel evaluation in which a missing channel grants nothing, so it looks like a forbidden one.
pub(super) async fn canvas_access(
    state: &AppState,
    user_id: crate::ids::UserId,
    channel_id: ChannelId,
) -> Result<Permissions, ApiError> {
    let permissions = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    require_open_surface(state, channel_id).await?;
    if !permissions.contains(Permissions::USE_CANVAS) {
        return Err(ApiError::Lacks(Permissions::USE_CANVAS));
    }
    Ok(permissions)
}

/// Whether the caller may draw on this channel now: [`canvas_access`], and no timeout.
pub(in crate::http) async fn ensure_may_draw(
    state: &AppState,
    user_id: crate::ids::UserId,
    channel_id: ChannelId,
) -> Result<Permissions, ApiError> {
    let permissions = canvas_access(state, user_id, channel_id).await?;
    if state.store.timed_out_until(user_id).await?.is_some() {
        return Err(ApiError::Forbidden);
    }
    Ok(permissions)
}

/// Whether the caller may mark a shared screen: the draw bits and no timeout, on any channel with a call, whether or not its board is open.
///
/// Screen stamps (decision 0121) are not board routes, so the surface gate does not apply.
pub(in crate::http) async fn ensure_may_mark_screen(
    state: &AppState,
    user_id: crate::ids::UserId,
    channel_id: ChannelId,
) -> Result<Permissions, ApiError> {
    let permissions = state
        .store
        .permissions_in_channel(user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    if !permissions.contains(Permissions::USE_CANVAS) {
        return Err(ApiError::Lacks(Permissions::USE_CANVAS));
    }
    if state.store.timed_out_until(user_id).await?.is_some() {
        return Err(ApiError::Forbidden);
    }
    Ok(permissions)
}

/// `POST /channels/{channel_id}/canvas/objects`.
///
/// Idempotent by `id`: a replay answers with the stored row, its original
/// `seq` intact, writes nothing, and - the part worth stating - publishes
/// nothing, so a retry after a lost response cannot fan a duplicate frame out
/// to every viewer.
pub(in crate::http) async fn place(
    AuthedLimited(ctx): AuthedLimited<CANVAS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(params): Json<PlaceParams>,
) -> Result<(axum::http::StatusCode, Json<CanvasObjectDto>), ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let id = CanvasObjectId(parse_uuid(&params.id)?);

    ensure_may_draw(&state, ctx.user_id, channel_id).await?;

    let place = validate_place(params)?;
    new_account::ask(&state, ctx.user_id, Act::Show(&[&place.props])).await?;
    if place.attachment.is_some() {
        new_account::ask(&state, ctx.user_id, Act::Attach).await?;
    }
    if let Some(tile) = &place.module_tile {
        super::canvas_module_tiles::authorize_place(&state, ctx.user_id, tile).await?;
    }

    let placement = state
        .store
        .place_canvas_object(channel_id, ctx.user_id, id, place.request())
        .await
        .map_err(place_error_api)?;

    // No await between the commit and this call; see `ws::permission_cache`.
    if placement.fresh {
        state.hub.publish(Event::Canvas(CanvasEvent::ObjectPlaced {
            channel_id,
            object: Arc::new(placement.object.clone()),
        }));
    }

    Ok((
        axum::http::StatusCode::CREATED,
        Json(CanvasObjectDto::from(placement.object)),
    ))
}

#[cfg(test)]
mod tests {
    use super::{check_emoji_key, image_attachment};
    use serde_json::json;

    #[test]
    fn an_emoji_object_carries_one_reaction_key_and_no_free_text() {
        assert!(check_emoji_key(&json!({ "emoji": "\u{1F44D}" })).is_ok());
        assert!(check_emoji_key(&json!({ "emoji": ":party:" })).is_ok());
        assert!(check_emoji_key(&json!({ "emoji": "hello there" })).is_err());
        assert!(check_emoji_key(&json!({})).is_err());
        assert!(check_emoji_key(&json!({ "emoji": 7 })).is_err());
    }

    #[test]
    fn a_valid_attachment_id_parses_to_thirty_two_bytes() {
        let props = json!({ "attachment": "0".repeat(64) });
        let Ok(bytes) = image_attachment(&props) else {
            panic!("a well-formed 32-byte id parses");
        };
        assert_eq!(bytes.len(), 32);
    }

    /// The field must be present and a string: a missing key and a non-string
    /// value are both refused, so an image object can never be placed pointing
    /// at nothing.
    #[test]
    fn a_missing_or_non_string_attachment_is_refused() {
        assert!(image_attachment(&json!({})).is_err());
        assert!(image_attachment(&json!({ "attachment": 7 })).is_err());
    }

    #[test]
    fn a_malformed_or_wrong_length_attachment_is_refused() {
        assert!(image_attachment(&json!({ "attachment": "not hex" })).is_err());
        assert!(image_attachment(&json!({ "attachment": "abcd" })).is_err());
    }
}
