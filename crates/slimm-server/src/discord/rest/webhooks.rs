// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Webhooks: making, listing, renaming and deleting them.

use axum::body::Body;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::webhook::{NAME_MAX, TYPE_INCOMING, Webhook as WireWebhook};
use uuid::Uuid;

use super::caller::{At, Caller};
use super::hook::{Holder, described};
use super::users::{new_picture, present};
use crate::discord::Discord;
use crate::discord::compose::read_pictures;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::Native;
use crate::discord::view::picture_hash;
use crate::ids::WebhookId;
use crate::ratelimit::Class;
use crate::store::{AuditLine, Webhook};

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}/webhooks", get(of_channel).post(create))
        .route("/guilds/{guild}/webhooks", get(of_guild))
        .route("/webhooks/{app}", get(one).patch(change).delete(delete))
        .route(
            "/webhooks/{app}/{token}",
            get(own).patch(change_own).delete(delete_own),
        )
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Wanted {
    name: Option<String>,
    channel_id: Option<Snowflake>,
    /// A `data:` address; null takes the picture away.
    #[serde(deserialize_with = "present")]
    avatar: Option<Value>,
}

/// Bytes for a new picture, or none to take it away.
type NewPicture = Option<Vec<u8>>;

impl Wanted {
    fn picture(&self) -> Result<Option<NewPicture>, FieldErrors> {
        new_picture("avatar", self.avatar.as_ref())
    }

    /// The new name, if one is asked for.
    fn name(&self) -> Answer<Option<&str>> {
        let Some(name) = self.name.as_deref().map(str::trim) else {
            return Ok(None);
        };
        let mut wrong = FieldErrors::default();
        wrong.length("name", name, 1, NAME_MAX);
        wrong.done()?;
        Ok(Some(name))
    }
}

#[derive(Deserialize)]
struct Listed {
    id: Uuid,
}

#[derive(Deserialize)]
struct Made {
    webhook: Listed,
}

impl Caller {
    /// The webhooks the native list shows this bot, which decides who may see which.
    async fn listed_webhooks(&self) -> Answer<Vec<Webhook>> {
        let listed: Vec<Listed> = self.native.get("/webhooks").await?;
        let mut all = self.view.store().list_webhooks().await?;
        all.retain(|webhook| listed.iter().any(|one| one.id == webhook.id.0));
        // An administrator is listed what is left of a deleted channel too, natively.
        let mut seen = Vec::with_capacity(all.len());
        for webhook in all {
            if self.view.sees(webhook.channel_id).await? {
                seen.push(webhook);
            }
        }
        Ok(seen)
    }

    async fn webhook(&self, id: Snowflake) -> Answer<Webhook> {
        let found = self.view.ids().find(Kind::Webhook, id).await?;
        let mut all = self.listed_webhooks().await?.into_iter();
        let found = all.find(|webhook| Some(webhook.id.0) == found);
        found.or_unknown(error::UNKNOWN_WEBHOOK)
    }

    /// These webhooks, with the token of each the bot made itself.
    async fn show_webhooks(&self, all: Vec<Webhook>) -> Answer<Vec<WireWebhook>> {
        let (view, ids) = (&self.view, self.view.ids());
        let mut tokens = view.store().bot_webhook_tokens(view.bot()).await?;
        let key = view.store().discord_key().await?;
        let mut wire = Vec::with_capacity(all.len());
        for webhook in all {
            let account = webhook.principal_id.0;
            let picture = |at| picture_hash(&key, "avatar", account, at);
            let mut shown = WireWebhook {
                avatar: webhook.avatar_updated_at.map(picture),
                id: ids.out(Kind::Webhook, webhook.id.0).await?,
                kind: TYPE_INCOMING,
                guild_id: Some(view.guild_id().await?),
                channel_id: Some(ids.channel(webhook.channel_id).await?),
                name: Some(webhook.label),
                token: tokens.remove(&webhook.id),
                ..WireWebhook::default()
            };
            if let Some(maker) = webhook.created_by {
                let user = view.user_or_gone(maker).await?;
                shown.application_id = user.bot.then_some(user.id);
                shown.user = Some(user);
            }
            if let Some(token) = &shown.token {
                let path = format!("/api/webhooks/{}/{token}", shown.id);
                shown.url = Some(view.origin.http(&path));
            }
            wire.push(shown);
        }
        Ok(wire)
    }

    /// Those of the webhooks these lines are about that are still there, as someone reads them who
    /// may not post with them.
    pub(super) async fn webhooks_named(&self, lines: &[AuditLine]) -> Answer<Vec<WireWebhook>> {
        let named = |webhook: &Webhook| {
            lines.iter().any(|line| match line {
                AuditLine::Moderation(line) => line.subject_id == webhook.principal_id,
                AuditLine::Admin(line) => {
                    line.action.starts_with("webhook.")
                        && line.target_id == Some(webhook.id.0.to_string())
                }
            })
        };
        let mut all = self.listed_webhooks().await?;
        all.retain(named);
        let mut shown = self.show_webhooks(all).await?;
        for webhook in &mut shown {
            webhook.token = None;
            webhook.url = None;
        }
        Ok(shown)
    }

    async fn show_webhook(&self, id: WebhookId) -> Answer<Json<WireWebhook>> {
        let found = self.view.store().webhook_by_id(id).await?;
        let found = found.or_unknown(error::UNKNOWN_WEBHOOK)?;
        let mut shown = self.show_webhooks(vec![found]).await?;
        shown.pop().map(Json).or_unknown(error::UNKNOWN_WEBHOOK)
    }
}

async fn of_channel(caller: Caller, At(channel): At<Snowflake>) -> Answer<Json<Vec<WireWebhook>>> {
    let channel = caller.channel(channel).await?.id;
    let mut all = caller.listed_webhooks().await?;
    all.retain(|webhook| webhook.channel_id == channel);
    caller.show_webhooks(all).await.map(Json)
}

async fn of_guild(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Vec<WireWebhook>>> {
    caller.guild(guild).await?;
    let all = caller.listed_webhooks().await?;
    caller.show_webhooks(all).await.map(Json)
}

async fn create(
    caller: Caller,
    At(channel): At<Snowflake>,
    request: Request,
) -> Answer<Json<WireWebhook>> {
    let channel = caller.channel(channel).await?;
    if channel.is_thread() {
        caller.charge(Class::Write)?;
        return Err(error::WRONG_CHANNEL_TYPE.into());
    }
    let wanted: Wanted = read_pictures(request).await?;
    let Some(name) = wanted.name()? else {
        let mut wrong = FieldErrors::default();
        wrong.required("name");
        return Err(wrong.into());
    };
    let picture = wanted.picture()?;
    let body = json!({"channel_id": channel.id.0, "label": name});
    let made = caller.native.post::<Made>("/webhooks", &body).await;
    if made
        .as_ref()
        .is_err_and(|refused| refused.code.as_deref() == Some("too_many_webhooks"))
    {
        return Err(error::TOO_MANY_WEBHOOKS.into());
    }
    let made = made.or_unknown(error::WRONG_CHANNEL_TYPE)?;
    let id = WebhookId(made.webhook.id);
    if let Err(refused) = set_picture(&caller.native, id, picture.filter(Option::is_some)).await {
        // Nothing is left of one that was refused.
        revoke(&caller.native, id).await?;
        return Err(refused);
    }
    caller.show_webhook(id).await
}

async fn one(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<WireWebhook>> {
    let webhook = caller.webhook(id).await?;
    caller.show_webhook(webhook.id).await
}

async fn change(
    caller: Caller,
    At(id): At<Snowflake>,
    request: Request,
) -> Answer<Json<WireWebhook>> {
    let webhook = caller.webhook(id).await?;
    let wanted: Wanted = read_pictures(request).await?;
    if let Some(channel) = wanted.channel_id
        && caller.channel(channel).await?.id != webhook.channel_id
    {
        // Decision 0030: an address in use elsewhere must not start posting to another place.
        let said = "A webhook stays in its channel on this server. Make one in the other channel.";
        return Err(FieldErrors::one("channel_id", "BASE_TYPE_BAD_VALUE", said).into());
    }
    let (name, picture) = (wanted.name()?, wanted.picture()?);
    rename(&caller.native, webhook.id, name).await?;
    set_picture(&caller.native, webhook.id, picture).await?;
    caller.show_webhook(webhook.id).await
}

async fn rename(native: &Native, id: WebhookId, name: Option<&str>) -> Answer<()> {
    let Some(name) = name else {
        return Ok(());
    };
    let body = json!({"label": name});
    let path = format!("/webhooks/{id}");
    let done = native.done(Method::PATCH, &path, Some(&body)).await;
    done.or_unknown(error::UNKNOWN_WEBHOOK)
}

/// Gives it another picture or takes it away; `None` leaves it as it is.
async fn set_picture(native: &Native, id: WebhookId, new: Option<NewPicture>) -> Answer<()> {
    let path = format!("/webhooks/{id}/avatar");
    match new {
        None => Ok(()),
        Some(None) => {
            let done = native.done(Method::DELETE, &path, None::<&Value>).await;
            done.or_unknown(error::UNKNOWN_WEBHOOK)
        }
        Some(Some(bytes)) => {
            let request = Request::post(path).body(Body::from(bytes));
            let request = request.map_err(|error| Fault::Broken(error.into()))?;
            native.raw(request).await?;
            Ok(())
        }
    }
}

async fn revoke(native: &Native, id: WebhookId) -> Answer<StatusCode> {
    let path = format!("/webhooks/{id}/revoke");
    let done = native.done(Method::POST, &path, None::<&Value>).await;
    done.or_unknown(error::UNKNOWN_WEBHOOK)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn delete(caller: Caller, At(id): At<Snowflake>) -> Answer<StatusCode> {
    let webhook = caller.webhook(id).await?;
    revoke(&caller.native, webhook.id).await
}

async fn own(At(_): At<(Snowflake, String)>, holder: Holder) -> Answer<Json<WireWebhook>> {
    let shown = match &holder {
        Holder::Hook(hook) => {
            hook.native.charge(&hook.discord, Class::AuthedRead)?;
            described(&hook.discord, &hook.webhook, &hook.token).await?
        }
        Holder::Plain(hook) => described(&hook.discord, &hook.webhook, &hook.token).await?,
        Holder::Visit(_) => return Err(error::UNKNOWN_WEBHOOK.into()),
    };
    Ok(Json(shown))
}

async fn change_own(
    At(_): At<(Snowflake, String)>,
    holder: Holder,
    request: Request,
) -> Answer<Json<WireWebhook>> {
    let mut hook = holder.hook()?;
    let wanted: Wanted = read_pictures(request).await?;
    let (name, picture) = (wanted.name()?, wanted.picture()?);
    rename(&hook.native, hook.webhook.id, name).await?;
    set_picture(&hook.native, hook.webhook.id, picture).await?;
    if let Some(name) = name {
        name.clone_into(&mut hook.webhook.label);
    }
    let shown = described(&hook.discord, &hook.webhook, &hook.token).await?;
    Ok(Json(shown))
}

async fn delete_own(At(_): At<(Snowflake, String)>, holder: Holder) -> Answer<StatusCode> {
    let hook = holder.hook()?;
    revoke(&hook.native, hook.webhook.id).await
}
