// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Incoming webhook delivery: the one route a webhook credential can use.
//!
//! See `docs/decisions/0030-incoming-webhooks.md`. Everything downstream of
//! resolving the credential reuses the ordinary send path unchanged - the
//! same store insert, mention resolution, hub fan-out and push wake a normal
//! `POST /channels/{channel_id}/messages` triggers - which is deliberate: a
//! webhook message is attributable, reportable and moderator-deletable with
//! no new code precisely because it is a message like any other, authored by
//! a user-shaped principal.
//!
//! What is different here, and is the whole of this file:
//!
//! - No `Authed`. The credential is a `(webhook_id, token)` pair in the path,
//!   never a bearer token, so this never goes through the extractor every
//!   other route shares - there is no session for it to resolve to.
//! - No permission bit check. A webhook has exactly one verb on exactly one
//!   channel, fixed at mint, so the only question is whether the credential
//!   still resolves at all; see `Store::authenticate_webhook`'s own doc. The one
//!   exception is a webhook a bot made through the Discord-compatible API, which
//!   posts only while that bot could: see [`require_its_bot`]. A module's deny-only `message.send` hook still runs, as on every send.
//! - Two rate-limit buckets in a specific order, the second charged directly
//!   against the limiter rather than through `enforce`: see [`deliver`]'s
//!   own doc.
//! - A permissive request body: an unrecognised field is accepted and
//!   discarded rather than refused, which is what `#[derive(Deserialize)]`
//!   already does for any field [`DeliverRequest`] does not name, with no
//!   `deny_unknown_fields` to opt back into the ordinary refusal.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::AppState;
use super::channel_slow_mode::enforce_slow_mode;
use super::embeds;
use super::error::ApiError;
use super::extract::{Json, Query, RateLimited, WEBHOOK};
use super::messages::{parse_uuid, validate_content};
use super::module_hooks::{Draft, Field, HookPoint, guard_write};
use super::post_commit::after_commit;
use crate::hub::{CreatedLookups, Event, MessageEvent};
use crate::ids::{MessageId, UserId, WebhookId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{DM_CHANNEL_KIND, NewMessage, SendRules, Wake, WebhookContext};

/// Same ceiling as an ordinary send's body limit
/// (`messages::MESSAGE_BODY_LIMIT`); a Discord-shaped payload with an
/// honoured `content`, `username` and `embeds` is not meaningfully larger
/// than a plain send.
const BODY_LIMIT: usize = 64 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/webhooks/{webhook_id}/{token}", post(deliver))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// The header a caller sends to make a retried delivery idempotent - see this
/// module's own doc and `docs/decisions/0030-incoming-webhooks.md`'s "Replay"
/// section. Absent, every delivery mints a fresh message id and the caller
/// gets ordinary at-least-once behaviour (a duplicate on a retry).
const IDEMPOTENCY_KEY_HEADER: &str = "idempotency-key";

/// Discord's flag for a message that is only components, which a webhook cannot send here.
const FLAG_COMPONENTS_V2: u64 = 1 << 15;

/// A Discord-shaped incoming-webhook body. Only `content`, `username`, `avatar_url`, `embeds`,
/// one bit of `flags` and `allowed_mentions` are read; every other field Discord defines (`tts`, `components`, `thread_name`, `poll`, `attachments`) - and anything neither this shape nor Discord's ever
/// named - is accepted and silently discarded, never a 400. See this file's
/// own doc for why no `deny_unknown_fields` is the whole mechanism.
#[derive(Deserialize)]
struct DeliverRequest {
    #[serde(default)]
    content: Option<String>,
    /// A per-post label, shown in the name slot beside the always-on
    /// `Webhook` badge. Never written to the principal's own
    /// `display_name` and never returned as a message's
    /// `author_display_name` - see the decision record's "`username`
    /// becomes a label" section. Read back as a message's `webhook_username`.
    #[serde(default)]
    username: Option<String>,
    /// The picture beside that label, by the rules of an embed's; see [`super::webhook_pictures`].
    #[serde(default)]
    avatar_url: Option<serde_json::Value>,
    /// Structured content; caps are shared with the ordinary send route.
    #[serde(default, deserialize_with = "embeds::null_as_empty")]
    embeds: Vec<embeds::WebhookEmbed>,
    /// Narrows which mentions resolve; never widens them.
    #[serde(default)]
    allowed_mentions: Option<serde_json::Value>,
    #[serde(default)]
    flags: Option<serde_json::Value>,
    /// A bot's field of `sendMessage`, refused here rather than lost: a webhook has `username`.
    #[serde(default)]
    agent_name: Option<serde_json::Value>,
}

/// The only members a mention may reach, or `None` when `parse` still allows every user.
/// A shape that cannot be read narrows nothing, and a user that cannot be read is skipped.
fn only_mentioned(allowed: &serde_json::Value) -> Option<Vec<UserId>> {
    let strings = |field: &str| -> Vec<String> {
        let items = allowed.get(field).and_then(serde_json::Value::as_array);
        items.into_iter().flatten().map(string_or_number).collect()
    };
    allowed.as_object()?;
    if strings("parse").iter().any(|kind| kind == "users") {
        return None;
    }
    let listed = strings("users")
        .into_iter()
        .filter_map(|id| Uuid::parse_str(&id).ok());
    Some(listed.map(UserId).collect())
}

fn string_or_number(value: &serde_json::Value) -> String {
    match value {
        serde_json::Value::String(text) => text.clone(),
        other => other.to_string(),
    }
}

#[derive(Deserialize)]
struct DeliverParams {
    #[serde(default)]
    wait: bool,
}

/// The minimal acknowledgement `?wait=true` asks for - never the full
/// `Message` DTO, which carries per-viewer fields (`mentions_me`, a
/// reaction's own `reacted`) that mean nothing for a caller that is not a
/// viewer. See the decision record's "Response shape" section.
#[derive(Serialize)]
struct DeliveredDto {
    id: String,
    channel_id: String,
    seq: i64,
    created_at: i64,
}

/// Longest a `username` label may be - the same ceiling
/// `validate_label` gives a display name, since this fills the identical
/// visual slot.
pub(super) const USERNAME_MAX_CHARS: usize = crate::limits::MAX_NAME_CHARS;

/// The name one post asks to be shown under, or `None` for the webhook's own.
pub(super) fn post_name(asked: Option<&str>) -> Result<Option<String>, ApiError> {
    shown_name("username", asked)
}

/// [`post_name`] for the request's own `field`, which a refusal names.
pub(super) fn shown_name(field: &str, asked: Option<&str>) -> Result<Option<String>, ApiError> {
    let Some(name) = asked.map(str::trim) else {
        return Ok(None);
    };
    if super::hidden_chars::draws_nothing(name) {
        return Ok(None);
    }
    if name.chars().count() > USERNAME_MAX_CHARS {
        return Err(ApiError::BadRequestDetail(format!(
            "{field} is {}",
            crate::limits::chars_over_limit(
                name.chars().count() - USERNAME_MAX_CHARS,
                USERNAME_MAX_CHARS,
            ),
        )));
    }
    if name.chars().any(super::hidden_chars::is_hidden_char) {
        return Err(ApiError::BadRequestDetail(format!(
            "{field} must not contain control or invisible characters"
        )));
    }
    Ok(Some(name.to_owned()))
}

/// The answer for a webhook the caller may not know exists.
const NO_WEBHOOK: ApiError = ApiError::NotFound("no such webhook");

/// Refuses a webhook whose principal is timed out, since delivery checks no permission bit, or whose
/// channel no longer takes its posts: a deleted channel takes none, and a direct message never
/// did (decision 0030), whatever a row minted before that rule says.
async fn require_may_deliver(state: &AppState, webhook: &WebhookContext) -> Result<(), ApiError> {
    super::participant::require_not_timed_out(state, webhook.principal_id).await?;
    match state.store.channel(webhook.channel_id).await? {
        Some(channel) if channel.kind != DM_CHANNEL_KIND => {}
        _ => return Err(NO_WEBHOOK),
    }
    require_its_bot(state, webhook).await
}

/// A bot's webhook has the bot's session and rights here too, as at its Discord-shaped address.
async fn require_its_bot(state: &AppState, webhook: &WebhookContext) -> Result<(), ApiError> {
    let Some(bot) = webhook.bot else {
        return Ok(());
    };
    if state.store.live_bot_session(bot).await?.is_none() {
        return Err(ApiError::NotFound("no such webhook"));
    }
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    super::write_refusal::require(state, bot, webhook.channel_id, needed).await
}

/// Delivers one webhook post.
///
/// Rate limiting is two independent charges against [`Class::Webhook`],
/// charged in the order `docs/decisions/0030-incoming-webhooks.md` requires.
/// The first is the `RateLimited` extractor, address-keyed exactly the way any
/// unauthenticated route's charge already is. It runs before the body is read,
/// so a request that trickles its body in still pays, and before the token
/// lookup, so an unknown-token flood costs a map probe rather than a database
/// query. The second, only once the credential resolves, keys on the
/// webhook's own principal id instead - never the caller's address, for the
/// same reason 0028 keys a bot's budget on its account rather than wherever
/// it happens to be calling from - which the extractor has no shape for, so it
/// is charged directly against the limiter.
///
/// A malformed id is a 400. Every other failure past the rate limit - an
/// unknown id, a wrong token, a revoked one, or a removed principal - answers
/// with the same 404, so this route is never an existence oracle for which
/// webhook ids are live. Only a caller holding the real token learns of a timeout.
async fn deliver(
    _limited: RateLimited<WEBHOOK>,
    State(state): State<AppState>,
    parts: Parts,
    Path((webhook_id, token)): Path<(String, String)>,
    Query(params): Query<DeliverParams>,
    Json(body): Json<DeliverRequest>,
) -> Result<Response, ApiError> {
    let webhook_id = WebhookId(parse_uuid(&webhook_id)?);
    let Some(context) = state.store.authenticate_webhook(webhook_id, &token).await? else {
        return Err(NO_WEBHOOK);
    };

    let principal_key = format!("u:{}", context.principal_id);
    state.limiter.admit(Class::Webhook, &principal_key)?;
    super::finish_writes::belongs_to(&principal_key)?;
    require_may_deliver(&state, &context).await?;

    if body.agent_name.is_some() {
        return Err(ApiError::BadRequest(
            "agent_name is for bot accounts only; a webhook names its post with username",
        ));
    }
    let flags = body.flags.as_ref().and_then(serde_json::Value::as_u64);
    if flags.unwrap_or(0) & FLAG_COMPONENTS_V2 != 0 {
        // Said, because the pieces would be lost without a word.
        return Err(ApiError::BadRequest(
            "a webhook cannot send a message made of components; use content or embeds",
        ));
    }

    let mut embeds = embeds::build_embeds(
        body.embeds.into_iter().map(Into::into).collect(),
        &state.link_previews,
    )?;
    // Sonarr, Radarr and the like send an embed per event and no content at all.
    let carries_more = embeds::any_visible(&embeds);
    let content = &*validate_content(body.content.as_deref().unwrap_or(""), carries_more)?;
    let mut username = post_name(body.username.as_deref())?;
    let asked = body.avatar_url.as_ref().and_then(serde_json::Value::as_str);
    let mut picture = super::webhook_pictures::taken(asked, false, &state.link_previews);

    let id = idempotent_message_id(&parts, webhook_id);
    let channel_id = context.channel_id;
    let stored_already = state.store.message_including_deleted(id).await?.is_some();
    if stored_already {
        // A retry completes what the first attempt never wrote and leaves what it did.
        if !state.store.embeds_for_messages(&[id]).await?.is_empty() {
            embeds.clear();
        }
        if state.store.webhook_message_username(id).await?.is_some() {
            username = None;
        }
        let pictures = state.store.webhook_pictures_for_messages(&[id]).await?;
        if !pictures.is_empty() {
            picture = None;
        }
        // Nothing is left to complete once it was deleted.
        if state.store.message_is_deleted(id).await? {
            embeds.clear();
            (username, picture) = (None, None);
        }
    }
    let slow_mode_window_ms = match stored_already {
        true => None,
        false => enforce_slow_mode(&state, channel_id, context.principal_id).await?,
    };

    let draft = Draft {
        point: HookPoint::PreSend,
        channel_id,
        actor: context.principal_id,
        reply_to: None,
        content: (!stored_already).then_some(content),
        carries_more,
        own_module: None,
    };
    // The name first: it is on show with every message, and a long payload can use up the hooks' budget.
    let mut fields: Vec<Field<'_>> = username
        .as_mut()
        .map(|name| Field::new(name, USERNAME_MAX_CHARS))
        .into_iter()
        .collect();
    fields.extend(embeds::text_fields(&mut embeds));
    let still_may = async {
        match state.store.authenticate_webhook(webhook_id, &token).await? {
            Some(now) => require_may_deliver(&state, &now).await,
            None => Err(NO_WEBHOOK),
        }
    };
    let intercepted = guard_write(&state, &draft, &mut fields, still_may).await?;
    let mention_only = body.allowed_mentions.as_ref().and_then(only_mentioned);
    let content = intercepted.text(content);
    let wake = Wake {
        mention_only: mention_only.clone(),
        ..Wake::by(context.principal_id)
    };
    let presence = state.hub.presence();
    let wake = state
        .push
        .owed(wake, (channel_id, content), (&state.store, &presence))
        .await;
    let sent = state
        .store
        .send_message_with(
            NewMessage::plain(channel_id, context.principal_id, id, content),
            SendRules {
                slow_mode_window_ms,
                read_by_author: false,
                hides_previews: false,
                wake,
            },
        )
        .await?;
    if sent.fresh {
        intercepted.save_annotations(&state, id).await;
    }

    if let Some(username) = username.as_deref() {
        after_commit(
            "its username",
            state
                .store
                .set_webhook_message_username(sent.message.id, username)
                .await,
        );
    }
    if let Some(url) = picture.as_deref() {
        after_commit(
            "its picture",
            state
                .store
                .set_webhook_message_picture(sent.message.id, url)
                .await,
        );
    }
    let stored_embeds = after_commit(
        "its embeds",
        embeds::store_and_reload(&state, sent.message.id, sent.fresh, &embeds).await,
    );
    after_commit(
        "its mentions",
        super::message_mentions::resolve_and_store_under(
            &state,
            channel_id,
            (context.principal_id, Some(context.principal_id)),
            sent.message.id,
            &sent.message.content,
            (None, &[]),
            mention_only.as_deref(),
        )
        .await,
    );
    if sent.fresh {
        state.hub.publish(Event::Message(MessageEvent::Created {
            message: std::sync::Arc::new(sent.message.clone()),
            attachments: std::sync::Arc::new(Vec::new()),
            forwarded: None,
            app_surface: None,
            code_run: None,
            poll: None,
            embeds: std::sync::Arc::new(stored_embeds),
            call: None,
            components: std::sync::Arc::new(Vec::new()),
            lookups: std::sync::Arc::new(
                CreatedLookups::default()
                    .silenced(mention_only.as_ref().is_some_and(Vec::is_empty)),
            ),
        }));
        state.push.notify_message(
            state.store.clone(),
            crate::push::SentMessage {
                channel_id,
                author_id: context.principal_id,
                message_id: sent.message.id,
                seq: sent.message.seq,
                content: sent.message.content.clone(),
                presence: state.hub.presence(),
                reply_ping: None,
                mass_authority: Some(context.principal_id),
                mention_only,
            },
        );
        crate::thread_events::notify_reply(&state.store, &state.hub, channel_id).await;
    }

    after_commit(
        "its delivery stamp",
        state.store.touch_webhook_delivery(webhook_id).await,
    );

    if params.wait {
        Ok((
            StatusCode::OK,
            Json(DeliveredDto {
                id: sent.message.id.to_string(),
                channel_id: channel_id.to_string(),
                seq: sent.message.seq.0,
                created_at: sent.message.created_at,
            }),
        )
            .into_response())
    } else {
        Ok(StatusCode::NO_CONTENT.into_response())
    }
}

/// The message id this delivery writes under: derived deterministically from
/// `Idempotency-Key` when a caller sends one, so a retried request (a timeout,
/// a dropped response) lands on the exact same id and `Store::send_message`'s
/// own idempotency does the rest, with no new mechanism. A caller that sends
/// nothing gets a fresh id every time - ordinary at-least-once delivery, a
/// duplicate on a retry, never a silently dropped message; see
/// `docs/decisions/0030-incoming-webhooks.md`'s "Replay" section.
///
/// Namespaced on the webhook's own id, not a single fixed namespace, so two
/// different webhooks that both happen to use the key `"1"` never collide.
fn idempotent_message_id(parts: &Parts, webhook_id: WebhookId) -> MessageId {
    let key = parts
        .headers
        .get(IDEMPOTENCY_KEY_HEADER)
        .and_then(|value| value.to_str().ok())
        .map(str::trim)
        .filter(|key| !key.is_empty());
    match key {
        Some(key) => MessageId(Uuid::new_v5(&webhook_id.0, key.as_bytes())),
        None => MessageId::generate(),
    }
}
