// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Custom emoji: the deployment's own named images.
//!
//! Access is deliberately not the attachment rule. An attachment is readable
//! by whoever may view a channel referencing it; an emoji is readable by every
//! authenticated member, because it renders inside any message they may
//! already read, and gating it per channel would leak which channels use which
//! emoji. Writing is gated on MANAGE_SERVER, the bit that already means
//! "change what this deployment is".
//!
//! The bytes go through `media` and the `attachments` row exactly as a message
//! attachment does, so the storage, the sniffing and the dedup are one
//! implementation rather than two.
//!
//! Naming and creation live in [`crate::emoji`], shared with the bulk import,
//! so this module only turns one caller's request into that call and its
//! result into a status code.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::Response;
use axum::routing::{delete, get, post};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::asset_response::serve;
use super::error::{ApiError, RefusedItem};
use super::extract::Authed;
use super::extract::enforce;
use super::extract::require_manage_server;
use super::extract::{ASSET, AUTHED_READ, AuthedLimited, Bytes, Json, Query, UPLOAD, WRITE};
use super::manager_limited::ManagerLimited;
use super::storage_room::{Incoming, reserve_room};
use crate::emoji::bulk::{self, BulkAddError};
use crate::emoji::{self, AddError};
use crate::ids::EmojiId;
use crate::media;
use crate::ratelimit::Class;
use crate::store::{CustomEmoji, is_native_name};

/// The JSON body of a [`bulk_upload`] request base64-encodes every image, so
/// the wire body inflates by roughly a third over the decoded bytes
/// [`bulk::MAX_BULK_TOTAL_BYTES`] bounds; this leaves headroom for that plus
/// the surrounding JSON structure without letting the route buffer something
/// unbounded.
const BULK_BODY_LIMIT_BYTES: usize = (bulk::MAX_BULK_TOTAL_BYTES as usize / 3) * 4 + 65_536;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/emoji", get(list).post(upload))
        .route_layer(DefaultBodyLimit::max(emoji::MAX_IMAGE_BYTES as usize))
        .route("/emoji/{emoji_id}", delete(remove).patch(rename))
        .route("/emoji/{emoji_id}/image", get(image))
}

/// The pack import, mounted apart from [`routes`] because its body needs a longer request timeout.
pub fn bulk_routes() -> Router<AppState> {
    Router::new()
        .route("/emoji/bulk", post(bulk_upload))
        .route_layer(DefaultBodyLimit::max(BULK_BODY_LIMIT_BYTES))
}

// --- Wire types ---

#[derive(Debug, Serialize)]
pub struct CustomEmojiDto {
    pub id: String,
    pub name: String,
    pub uploader_id: Option<String>,
    pub created_at: i64,
    /// Set on an emoji only one bot writes with, which nobody is to be offered.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bot: Option<BotEmojiDto>,
    /// Upload response only: the name of an older emoji with exactly these
    /// bytes, so a client can offer to keep that one instead.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub same_image_as: Option<String>,
}

#[derive(Debug, Serialize)]
pub struct BotEmojiDto {
    pub id: String,
    /// What the bot calls it; the emoji's own `name` is what text and reactions hold.
    pub name: String,
}

impl From<CustomEmoji> for CustomEmojiDto {
    fn from(emoji: CustomEmoji) -> Self {
        Self {
            id: emoji.id,
            name: emoji.name,
            uploader_id: emoji.uploader_id,
            created_at: emoji.created_at,
            bot: emoji.bot.map(|bot| BotEmojiDto {
                id: bot.bot_id.to_string(),
                name: bot.name,
            }),
            same_image_as: None,
        }
    }
}

#[derive(Debug, Deserialize)]
pub struct UploadParams {
    pub name: String,
}

#[derive(Debug, Deserialize)]
struct RenameRequest {
    name: String,
}

#[derive(Debug, Deserialize)]
struct BulkUploadImage {
    name: String,
    /// Standard base64 of the image's raw bytes.
    data: String,
}

#[derive(Debug, Deserialize)]
struct BulkUploadRequest {
    images: Vec<BulkUploadImage>,
}

// --- Handlers ---

/// Every emoji in the deployment, for any authenticated caller, and after them those of other
/// servers that copied messages have which this caller may read.
async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<CustomEmojiDto>>, ApiError> {
    let mut emoji = state.store.list_custom_emoji().await?;
    emoji.extend(state.store.list_copied_emoji(ctx.user_id).await?);
    Ok(Json(emoji.into_iter().map(CustomEmojiDto::from).collect()))
}

/// Adds an emoji. The name is normalised to what a member can actually type
/// between colons, so `:Big Smile:` and `:big_smile:` cannot both exist and
/// then disagree about which one a message meant.
async fn upload(
    ManagerLimited(ctx): ManagerLimited<UPLOAD>,
    Query(params): Query<UploadParams>,
    State(state): State<AppState>,
    Bytes(body): Bytes,
) -> Result<(StatusCode, Json<CustomEmojiDto>), ApiError> {
    let _room = reserve_room(&state, Incoming::unwritten(body.len() as i64), None).await?;
    let created = emoji::add_emoji(
        &state.store,
        &state.media,
        &params.name,
        body.to_vec(),
        Some(ctx.user_id),
    )
    .await
    .map_err(refusal)?;
    state.hub.emoji_changed(true);
    let same_image_as = state
        .store
        .other_emoji_with_image(&created.sha256, &created.id)
        .await?;

    Ok((
        StatusCode::CREATED,
        Json(CustomEmojiDto {
            same_image_as,
            ..created.into()
        }),
    ))
}

/// Adds several emoji from one request, charged once against `Class::Upload`
/// however many images it carries - see [`bulk`]'s own module doc for why a
/// per-image charge made a large pack unimportable.
///
/// Validated and written as a whole: an unusable image or a name collision
/// anywhere in the batch refuses the entire request, as does a batch too large
/// for one call or for the remaining storage. The Space's emoji limit is the one
/// exception: what fits is added in order and the answer lists only those.
async fn bulk_upload(
    ManagerLimited(ctx): ManagerLimited<UPLOAD>,
    State(state): State<AppState>,
    Json(req): Json<BulkUploadRequest>,
) -> Result<(StatusCode, Json<Vec<CustomEmojiDto>>), ApiError> {
    if req.images.is_empty() {
        return Err(ApiError::BadRequest("no images given"));
    }
    if req.images.len() > bulk::MAX_BULK_IMAGES {
        return Err(ApiError::BadRequest("too many images in one request"));
    }

    let mut names = Vec::with_capacity(req.images.len());
    let mut items = Vec::with_capacity(req.images.len());
    let mut total_bytes: u64 = 0;
    for image in req.images {
        let bytes = BASE64
            .decode(&image.data)
            .map_err(|_| ApiError::BadRequest("image data must be base64"))?;
        total_bytes = total_bytes.saturating_add(bytes.len() as u64);
        names.push(image.name.clone());
        items.push((image.name, bytes));
    }
    if total_bytes > bulk::MAX_BULK_TOTAL_BYTES {
        return Err(ApiError::BadRequest("too much image data in one request"));
    }

    let _room = reserve_room(&state, Incoming::unwritten(total_bytes as i64), None).await?;

    let created = bulk::add_emoji_bulk(&state.store, &state.media, items, Some(ctx.user_id))
        .await
        .map_err(|err| bulk_refusal(err, &names))?;
    state.hub.emoji_changed(true);

    Ok((
        StatusCode::CREATED,
        Json(created.into_iter().map(CustomEmojiDto::from).collect()),
    ))
}

/// Every refused image reuses [`said`]'s wording, prefixed with which image it
/// was; the first also sets the status and the `item_index` and `item_code` fields.
fn bulk_refusal(err: BulkAddError, names: &[String]) -> ApiError {
    let refused = match err {
        BulkAddError::Items(refused) => refused,
        BulkAddError::Storage(err) => {
            return err.context("failed to store a bulk-uploaded emoji").into();
        }
    };
    let mut items = Vec::with_capacity(refused.len());
    let mut first_status = None;
    for (index, error) in refused {
        let name = names.get(index).map(String::as_str).unwrap_or_default();
        let code = refusal_code(&error);
        let Some((status, message)) = said(&error) else {
            return ApiError::Internal;
        };
        first_status.get_or_insert(status);
        let error = format!("image {} ({name}): {message}", index + 1);
        items.push(RefusedItem { index, code, error });
    }
    let Some(first) = items.first() else {
        return ApiError::Internal;
    };
    ApiError::AtItem {
        status: first_status.unwrap_or(StatusCode::BAD_REQUEST),
        message: first.error.clone(),
        index: first.index,
        code: first.code,
        items,
        missing: None,
    }
}

/// The stable reason beside a refusal's sentence: `code`, or `item_code` for one of many.
fn refusal_code(err: &AddError) -> &'static str {
    match err {
        AddError::UnusableName => "unusable_name",
        AddError::Empty => "empty",
        AddError::TooLarge => "too_large",
        AddError::UnsupportedType => "unsupported_type",
        AddError::TooManyPixels => "too_many_pixels",
        AddError::NameTaken => "name_taken",
        AddError::BuiltinName => "builtin_name",
        AddError::Full | AddError::SpaceFull => "full",
        AddError::Storage(_) => "storage",
    }
}

/// The status and sentence each refusal deserves, or `None` for a failure of this server's own.
/// Everything but [`AddError::Storage`] is something about this request.
fn said(err: &AddError) -> Option<(StatusCode, &'static str)> {
    let (status, message) = match err {
        AddError::UnusableName => (
            StatusCode::BAD_REQUEST,
            "emoji name must be 1 to 32 characters of a-z, 0-9 or _",
        ),
        AddError::Empty => (StatusCode::BAD_REQUEST, "emoji is empty"),
        AddError::TooLarge => (StatusCode::BAD_REQUEST, "emoji is too large"),
        AddError::UnsupportedType => (StatusCode::BAD_REQUEST, "unsupported emoji type"),
        AddError::TooManyPixels => (
            StatusCode::BAD_REQUEST,
            "emoji must be at most 1024 pixels on a side",
        ),
        AddError::NameTaken => (
            StatusCode::CONFLICT,
            "an emoji with that name already exists",
        ),
        AddError::BuiltinName => (
            StatusCode::CONFLICT,
            "that name is a standard emoji's shortcode, pick another",
        ),
        AddError::Full => (StatusCode::CONFLICT, "the bot is at its emoji limit"),
        AddError::SpaceFull => (
            StatusCode::CONFLICT,
            "this Space is at its custom emoji limit",
        ),
        AddError::Storage(_) => return None,
    };
    Some((status, message))
}

fn refusal(err: AddError) -> ApiError {
    if let AddError::Storage(err) = err {
        return err.context("failed to store an emoji").into();
    }
    match said(&err) {
        Some((status, message)) => ApiError::Coded {
            status,
            message,
            code: refusal_code(&err),
        },
        None => ApiError::Internal,
    }
}

/// Removes an emoji. Idempotent: deleting one already gone is a 204, so a
/// retry never has to distinguish "gone" from "never existed".
async fn remove(
    Authed(ctx): Authed,
    parts: Parts,
    Path(emoji_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;

    let id = parse_id(&emoji_id)?;
    if let Some(in_space) = state.store.delete_custom_emoji(id).await? {
        state.hub.emoji_changed(in_space);
    } else if state.store.remove_copied_emoji(id).await? {
        state.hub.emoji_changed(false);
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Gives an emoji another name. Its reactions follow; text written with the old name does not.
async fn rename(
    ManagerLimited(_ctx): ManagerLimited<WRITE>,
    Path(emoji_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<RenameRequest>,
) -> Result<Json<CustomEmojiDto>, ApiError> {
    let renamed = emoji::rename_emoji(&state.store, parse_id(&emoji_id)?, &req.name).await;
    let emoji = renamed.map_err(refusal)?;
    let emoji = emoji.ok_or(ApiError::NotFound("emoji not found"))?;
    state.hub.emoji_changed(true);
    Ok(Json(emoji.into()))
}

/// Serves an emoji's bytes to any authenticated caller.
async fn image(
    AuthedLimited(_ctx): AuthedLimited<ASSET>,
    Path(emoji_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    // An emoji that came with copied messages is also asked for by the name in their text.
    if let Some(sha256) = state.store.copied_emoji_sha256(&emoji_id).await? {
        return picture(&state, &sha256).await;
    }
    if is_native_name(&emoji_id) {
        return Err(ApiError::NotFound("emoji not found"));
    }
    image_of(&state, parse_id(&emoji_id)?).await
}

/// The image itself, for a caller some route already let in.
pub(crate) async fn image_of(state: &AppState, id: EmojiId) -> Result<Response, ApiError> {
    let sha256 = state
        .store
        .custom_emoji_sha256(id)
        .await?
        .ok_or(ApiError::NotFound("emoji not found"))?;
    picture(state, &sha256).await
}

async fn picture(state: &AppState, sha256: &[u8]) -> Result<Response, ApiError> {
    let hex = media::to_hex(sha256);
    let meta = state
        .store
        .attachment_summary(sha256)
        .await?
        .ok_or(ApiError::NotFound("emoji not found"))?;
    let bytes = state.media.read_attachment(&hex).await.map_err(|err| {
        tracing::error!(error = %err, "failed to read a stored emoji");
        match err.kind() {
            // A lost file stays lost, so a client must not keep asking.
            std::io::ErrorKind::NotFound => ApiError::NotFound("emoji not found"),
            _ => ApiError::Internal,
        }
    })?;

    // serve already applies the immutable cache header, right for a content-addressed emoji.
    Ok(serve(bytes, &meta.content_type, &meta.filename))
}

// --- Helpers ---

fn parse_id(raw: &str) -> Result<EmojiId, ApiError> {
    raw.parse::<uuid::Uuid>()
        .map(EmojiId)
        .map_err(|_| ApiError::BadRequest("invalid emoji id"))
}
