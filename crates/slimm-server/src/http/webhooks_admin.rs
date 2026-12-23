// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Minting, listing, renaming, picturing, rotating and revoking webhooks. See
//! `docs/decisions/0030-incoming-webhooks.md`, and its "admin surface"
//! addendum for what this file's routes had to decide beyond delivery.
//!
//! `MANAGE_SERVER` is the gate, and every route also follows the webhook's
//! channel ([`Reach`]): one the caller cannot see is as good as missing, and a
//! credential that posts is only handed to someone who may post there. An
//! administrator lists and revokes every webhook, so none outlives its off switch. A bot that asks
//! through the Discord-compatible API may also hold a right it was approved for.
//!
//! Gated on `MANAGE_SERVER` exactly like `bots.rs`, and deliberately not
//! reusing any of its handlers: a webhook has no permissions to grant and no
//! session to revoke, so the shapes that make up most of that file (the
//! managed role, `require_human`, escalation guards) do not apply here.
//!
//! The token is returned exactly once, by [`create`], and unrecoverable
//! afterwards - the same shape `bots.rs::create` uses.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::{get, patch, post};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::auth::validate_label;
use super::discord_rights::require_webhook_manager;
use super::error::ApiError;
use super::extract::{Authed, AuthedLimited, Bytes, Json, UPLOAD, WRITE, enforce};
use super::messages::parse_uuid;
use super::post_commit::run_to_completion;
use super::space_owner::turn_to_judge;
use super::user_avatars::{avatar_was_cleared, fitted_avatar, write_avatar};
use super::users::AVATAR_MAX_BYTES;
use crate::hub::Event;
use crate::ids::{ChannelId, UserId, WebhookId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{DM_CHANNEL_KIND, User, Webhook};

/// A create or rename body is a channel id and a short label; nowhere near
/// the delivery route's own, much larger, body limit.
const BODY_LIMIT: usize = 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/webhooks", get(list).post(create))
        .route("/webhooks/{webhook_id}", patch(rename))
        .route("/webhooks/{webhook_id}/rotate", post(rotate))
        .route("/webhooks/{webhook_id}/revoke", post(revoke))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .merge(
            Router::new()
                .route(
                    "/webhooks/{webhook_id}/avatar",
                    post(set_picture)
                        .delete(remove_picture)
                        .layer(from_fn(run_to_completion)),
                )
                .layer(DefaultBodyLimit::max(AVATAR_MAX_BYTES as usize)),
        )
}

#[derive(Deserialize)]
struct CreateWebhookDto {
    channel_id: String,
    label: String,
}

#[derive(Deserialize)]
struct RenameWebhookDto {
    label: String,
}

/// A webhook, as the admin surface lists it. Never carries a token.
#[derive(Serialize)]
struct WebhookDto {
    id: String,
    /// The account its posts are by, whose picture is the webhook's: `GET /users/{id}/avatar`.
    user_id: String,
    avatar_updated_at: Option<i64>,
    channel_id: String,
    label: String,
    created_at: i64,
    last_delivery_at: Option<i64>,
    /// Absent if the admin who minted this has since deleted their own
    /// account; the webhook itself keeps working either way.
    created_by_display_name: Option<String>,
}

impl From<Webhook> for WebhookDto {
    fn from(webhook: Webhook) -> Self {
        Self {
            id: webhook.id.to_string(),
            user_id: webhook.principal_id.to_string(),
            avatar_updated_at: webhook.avatar_updated_at,
            channel_id: webhook.channel_id.to_string(),
            label: webhook.label,
            created_at: webhook.created_at,
            last_delivery_at: webhook.last_delivery_at,
            created_by_display_name: webhook.created_by_display_name,
        }
    }
}

/// A created webhook, with its delivery path. The only response that ever
/// carries it.
///
/// A path (`/webhooks/{id}/{token}`), not a full URL: the server has no
/// notion of its own externally reachable origin (it may sit behind a
/// reverse proxy at any hostname), while the client already knows the
/// address it is talking to this deployment on. The client joins the two to
/// show a pasteable URL.
#[derive(Serialize)]
struct NewWebhookDto {
    webhook: WebhookDto,
    delivery_path: String,
}

/// Tells whoever manages webhooks and sees the channel that its list is another now.
fn changed(state: &AppState, webhook: &Webhook) {
    let channel_id = webhook.channel_id;
    state.hub.publish(Event::WebhooksChanged { channel_id });
}

async fn list(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<Vec<WebhookDto>>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let webhooks = state.store.list_webhooks().await?;
    if is_administrator(&state, &parts, ctx.user_id).await? {
        return Ok(Json(webhooks.into_iter().map(WebhookDto::from).collect()));
    }
    let channels: Vec<ChannelId> = webhooks.iter().map(|w| w.channel_id).collect();
    let held = state
        .store
        .permissions_in_channels(ctx.user_id, &channels)
        .await?;
    let visible = webhooks.into_iter().filter(|webhook| {
        held.get(&webhook.channel_id)
            .is_some_and(|p| p.contains(Permissions::VIEW_CHANNEL))
    });
    Ok(Json(visible.map(WebhookDto::from).collect()))
}

/// Refuses a caller who may not manage webhooks, and says whether they are an administrator:
/// the one caller a webhook in a direct message or a deleted channel is still listed for.
async fn is_administrator(state: &AppState, parts: &Parts, user: UserId) -> Result<bool, ApiError> {
    let held = require_webhook_manager(state, parts, user).await?;
    Ok(held.contains(Permissions::ADMINISTRATOR))
}

/// What a caller may do with the webhooks of one channel.
enum Reach {
    /// They cannot see the channel, so its webhooks do not exist for them.
    Hidden,
    /// They can see it but not post in it: enough to rename or revoke.
    Visible,
    /// They could post there themselves, so they may hold a credential that does.
    Posting,
}

impl Reach {
    async fn of(state: &AppState, user: UserId, channel: ChannelId) -> Result<Self, ApiError> {
        let held = state.store.permissions_in_channel(user, channel).await?;
        Ok(if !held.contains(Permissions::VIEW_CHANNEL) {
            Self::Hidden
        } else if held.contains(Permissions::SEND_MESSAGES) {
            Self::Posting
        } else {
            Self::Visible
        })
    }
}

/// The webhook and the caller's reach over it, or the 404 a hidden one shares with a missing one.
async fn reachable(
    state: &AppState,
    user: UserId,
    webhook_id: WebhookId,
) -> Result<(Webhook, Reach), ApiError> {
    let missing = ApiError::NotFound("no such webhook");
    let Some(webhook) = state.store.webhook_by_id(webhook_id).await? else {
        return Err(missing);
    };
    match Reach::of(state, user, webhook.channel_id).await? {
        Reach::Hidden => Err(missing),
        reach => Ok((webhook, reach)),
    }
}

/// Only a bot is told this, through the Discord-compatible API.
const CHANNEL_IS_FULL: ApiError = ApiError::Coded {
    status: StatusCode::CONFLICT,
    message: "this channel has as many webhooks as it can hold",
    code: "too_many_webhooks",
};

/// Labels follow the same rule a display name does: `validate_label`, not a
/// bespoke check, so a webhook's name is held to the same bar a person's is.
///
/// A bot that asks through the Discord-compatible API is given a token that API can show it again.
async fn create(
    State(state): State<AppState>,
    parts: Parts,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<CreateWebhookDto>,
) -> Result<(StatusCode, Json<NewWebhookDto>), ApiError> {
    require_webhook_manager(&state, &parts, ctx.user_id).await?;

    let label = body.label.trim();
    validate_label(label, "label must be 1 to 64 characters")?;
    let channel_id = ChannelId(parse_uuid(&body.channel_id)?);
    // A direct message is its parties' alone: no webhook posts into one, whoever asks.
    let channel = state.store.channel(channel_id).await?;
    let Some(channel) = channel.filter(|channel| channel.kind != DM_CHANNEL_KIND) else {
        return Err(ApiError::NotFound("no such channel"));
    };
    // Whoever holds the address would write in a thread nobody let them into.
    if channel.private_under.is_some() {
        return Err(ApiError::BadRequest(
            "a private thread cannot have a webhook",
        ));
    }
    match Reach::of(&state, ctx.user_id, channel_id).await? {
        Reach::Hidden => return Err(ApiError::NotFound("no such channel")),
        Reach::Visible => return Err(ApiError::Forbidden),
        Reach::Posting => {}
    }

    let (store, by) = (&state.store, ctx.user_id);
    let minted = match super::in_process::is_inside(&parts) {
        true => {
            let made = store.create_bot_webhook(channel_id, label, by).await?;
            made.ok_or(CHANNEL_IS_FULL)?
        }
        false => store.create_webhook(channel_id, label, by).await?,
    };
    state.hub.publish(Event::WebhooksChanged { channel_id });
    let delivery_path = format!("/webhooks/{}/{}", minted.webhook.id, minted.token);
    Ok((
        StatusCode::CREATED,
        Json(NewWebhookDto {
            webhook: minted.webhook.into(),
            delivery_path,
        }),
    ))
}

/// Renames a webhook's admin-facing label. Returns 404 rather than a
/// permission-shaped refusal for an id that never existed, the same uniform
/// answer delivery gives an unknown id.
async fn rename(
    State(state): State<AppState>,
    parts: Parts,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(webhook_id): Path<String>,
    Json(body): Json<RenameWebhookDto>,
) -> Result<Json<WebhookDto>, ApiError> {
    require_webhook_manager(&state, &parts, ctx.user_id).await?;
    let webhook_id = WebhookId(parse_uuid(&webhook_id)?);

    let label = body.label.trim();
    validate_label(label, "label must be 1 to 64 characters")?;
    reachable(&state, ctx.user_id, webhook_id).await?;

    match state
        .store
        .rename_webhook(webhook_id, label, ctx.user_id)
        .await?
    {
        Some(webhook) => {
            changed(&state, &webhook);
            Ok(Json(webhook.into()))
        }
        None => Err(ApiError::NotFound("no such webhook")),
    }
}

/// The webhook a caller may give another picture, by the rule of [`rename`].
async fn to_picture(
    state: &AppState,
    parts: &Parts,
    user: UserId,
    webhook_id: &str,
) -> Result<Webhook, ApiError> {
    require_webhook_manager(state, parts, user).await?;
    let webhook_id = WebhookId(parse_uuid(webhook_id)?);
    Ok(reachable(state, user, webhook_id).await?.0)
}

/// The picture its posts show unless one brings its own, held to what a person's has to be.
async fn set_picture(
    State(state): State<AppState>,
    parts: Parts,
    AuthedLimited(ctx): AuthedLimited<UPLOAD>,
    Path(webhook_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<WebhookDto>, ApiError> {
    let account = to_picture(&state, &parts, ctx.user_id, &webhook_id)
        .await?
        .principal_id;
    let picture = fitted_avatar(&body).await?;
    let _guard = state.media.profile_guard().await;
    let before = state.media.read_avatar(&account.to_string()).await.ok();
    write_avatar(&state, account, picture).await?;
    let webhook = match store_picture(&state, &parts, ctx.user_id, &webhook_id).await {
        Ok(webhook) => webhook,
        Err(refused) => {
            put_back(&state, account, before).await;
            return Err(refused);
        }
    };
    state.hub.publish(Event::ProfileChanged(account));
    changed(&state, &webhook);
    let webhook = state.store.webhook_by_id(webhook.id).await?;
    let webhook = webhook.ok_or(ApiError::NotFound("no such webhook"))?;
    Ok(Json(webhook.into()))
}

/// Judged once more, for reading and fitting the picture took a while.
async fn store_picture(
    state: &AppState,
    parts: &Parts,
    user: UserId,
    webhook_id: &str,
) -> Result<Webhook, ApiError> {
    let (judge, turn) = turn_to_judge(state).await?;
    let webhook = to_picture(&judge, parts, user, webhook_id).await?;
    let stored = judge
        .store
        .set_avatar_updated_in(turn, webhook.principal_id);
    match stored.await? {
        Some(_) => Ok(webhook),
        None => Err(ApiError::NotFound("no such webhook")),
    }
}

/// The file as it was, or none if the account shows no picture. The caller holds the guard.
async fn put_back(state: &AppState, account: UserId, before: Option<Vec<u8>>) {
    let shown = state.store.user_profile(account).await;
    let has_one = |user: User| user.avatar_updated_at.is_some();
    let is_shown = shown.map_or(true, |user| user.is_some_and(has_one));
    let undone = match before.filter(|_| is_shown) {
        Some(before) => state.media.write_avatar(&account.to_string(), before).await,
        None => state.media.delete_avatar(&account.to_string()).await,
    };
    if let Err(err) = undone {
        tracing::warn!(error = %err, "failed to put back a webhook's picture");
    }
}

async fn remove_picture(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Path(webhook_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    to_picture(&state, &parts, ctx.user_id, &webhook_id).await?;
    let _guard = state.media.profile_guard().await;
    let (judge, turn) = turn_to_judge(&state).await?;
    let webhook = to_picture(&judge, &parts, ctx.user_id, &webhook_id).await?;
    let account = webhook.principal_id;
    judge.store.clear_avatar_in(turn, account).await?;
    avatar_was_cleared(&state, account, webhook.avatar_updated_at.is_some()).await;
    changed(&state, &webhook);
    Ok(StatusCode::NO_CONTENT)
}

/// Issues a new token for a webhook, keeping its principal. The old URL 404s
/// from the same commit; the new path is returned here and never again.
async fn rotate(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Path(webhook_id): Path<String>,
) -> Result<Json<NewWebhookDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_webhook_manager(&state, &parts, ctx.user_id).await?;
    let webhook_id = WebhookId(parse_uuid(&webhook_id)?);
    if !matches!(
        reachable(&state, ctx.user_id, webhook_id).await?,
        (_, Reach::Posting)
    ) {
        return Err(ApiError::Forbidden);
    }
    let Some((webhook, token)) = state.store.rotate_webhook(webhook_id, ctx.user_id).await? else {
        return Err(ApiError::NotFound("no such webhook"));
    };
    changed(&state, &webhook);
    let delivery_path = format!("/webhooks/{}/{}", webhook.id, token);
    Ok(Json(NewWebhookDto {
        webhook: webhook.into(),
        delivery_path,
    }))
}

/// Revokes a webhook. Its URL 404s on its very next delivery attempt - see
/// `Store::revoke_webhook`'s own doc for why there is nothing else to close.
async fn revoke(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Path(webhook_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let webhook_id = WebhookId(parse_uuid(&webhook_id)?);
    // Revoking hands out nothing, so an administrator may do it wherever the webhook points.
    if !is_administrator(&state, &parts, ctx.user_id).await? {
        reachable(&state, ctx.user_id, webhook_id).await?;
    }
    let webhook = state.store.webhook_by_id(webhook_id).await?;
    if !state.store.revoke_webhook(webhook_id, ctx.user_id).await? {
        return Err(ApiError::NotFound("no such webhook"));
    }
    if let Some(webhook) = webhook {
        changed(&state, &webhook);
    }
    Ok(StatusCode::NO_CONTENT)
}
