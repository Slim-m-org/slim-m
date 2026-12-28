// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot's own account, other people, and private conversations.

use axum::body::Body;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::{delete, get};
use axum::{Json, Router};
use base64::Engine as _;
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::Channel;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::user::{OwnUser, User};

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::compose::{read_json, read_pictures};
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::dto::Dm;
use crate::http::bot_emoji;
use crate::ids::ChannelId;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/users/@me", get(own).patch(change_own))
        .route("/users/@me/guilds", get(own_guilds))
        .route("/users/@me/guilds/{guild}", delete(leave))
        .route("/users/{user}/channels", get(no_private).post(open_private))
        .route("/users/{user}", get(user))
}

/// This server is the only one the bot is in and its token is for nothing else, so a bot that
/// leaves turns itself off; the owner gives it a new token to have it back.
async fn leave(caller: Caller, At(guild): At<Snowflake>) -> Answer<StatusCode> {
    caller.guild(guild).await?;
    let bot = caller.view.bot();
    let sessions = &caller.discord.sessions;
    // Each session says it when it learns that the token ended, so a refused leaving says nothing.
    sessions.set_leaving(bot, true);
    let path = format!("/bots/{bot}/revoke");
    let done = caller.native.done(Method::POST, &path, None::<&()>).await;
    if done.is_err() {
        sessions.set_leaving(bot, false);
    }
    done?;
    sessions.forget(bot);
    bot_emoji::leave(&caller.discord.app, bot).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn myself(caller: &Caller) -> Answer<Json<OwnUser>> {
    let user = caller.view.user(caller.view.bot()).await?;
    let user = user.or_unknown(error::UNKNOWN_USER)?;
    Ok(Json(OwnUser::from(user)))
}

async fn own(caller: Caller) -> Answer<Json<OwnUser>> {
    caller.charge(Class::AuthedRead)?;
    myself(&caller).await
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct OwnChange {
    username: Option<String>,
    /// A `data:` address; null takes the picture away.
    #[serde(deserialize_with = "present")]
    avatar: Option<Value>,
    #[serde(deserialize_with = "present")]
    banner: Option<Value>,
}

/// Which picture, and its new bytes; none takes it away.
type PictureChange = (&'static str, Option<Vec<u8>>);

impl OwnChange {
    /// What is to happen to each picture. Everything is read before anything is changed.
    fn pictures(&self) -> Result<Vec<PictureChange>, FieldErrors> {
        let mut changes = Vec::new();
        for (field, sent) in [("avatar", &self.avatar), ("banner", &self.banner)] {
            if let Some(bytes) = new_picture(field, sent.as_ref())? {
                changes.push((field, bytes));
            }
        }
        Ok(changes)
    }
}

/// What is sent for a picture: nothing, null to take it away, or its new bytes.
pub(super) fn new_picture(
    field: &str,
    sent: Option<&Value>,
) -> Result<Option<Option<Vec<u8>>>, FieldErrors> {
    let invalid = || FieldErrors::one(field, "IMAGE_INVALID", "Invalid image data");
    Ok(match sent {
        None => None,
        Some(Value::Null) => Some(None),
        Some(sent) => Some(Some(sent.as_str().and_then(picture).ok_or_else(invalid)?)),
    })
}

pub(super) fn present<'de, D: serde::Deserializer<'de>>(
    from: D,
) -> Result<Option<Value>, D::Error> {
    Value::deserialize(from).map(Some)
}

/// The bytes inside `data:image/png;base64,...`.
pub(super) fn picture(address: &str) -> Option<Vec<u8>> {
    let (kind, data) = address.strip_prefix("data:")?.split_once(',')?;
    kind.ends_with(";base64").then_some(())?;
    base64::engine::general_purpose::STANDARD.decode(data).ok()
}

/// A bot's name is its display name: that is what people see, and the short name it is
/// mentioned by belongs to whoever set it up.
async fn change_own(mut caller: Caller, request: Request) -> Answer<Json<OwnUser>> {
    let change: OwnChange = read_pictures(request).await?;
    let pictures = change.pictures()?;
    if let Some(name) = &change.username {
        let mut wrong = FieldErrors::default();
        wrong.length("username", name, 2, 32);
        wrong.done()?;
    }
    let is_upload = pictures.iter().any(|(_, bytes)| bytes.is_some());
    caller.charge(if is_upload {
        Class::Upload
    } else {
        Class::Write
    })?;
    caller.has_paid();
    if let Some(name) = &change.username {
        let body = json!({"display_name": name});
        caller
            .native
            .done(Method::PATCH, "/me", Some(&body))
            .await?;
    }
    for (field, bytes) in pictures {
        let path = format!("/me/{field}");
        let Some(bytes) = bytes else {
            caller
                .native
                .done(Method::DELETE, &path, None::<&()>)
                .await?;
            continue;
        };
        let request = Request::post(path).body(Body::from(bytes));
        let request = request.map_err(|error| Fault::Broken(error.into()))?;
        caller.native.raw(request).await?;
    }
    myself(&caller).await
}

async fn user(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<User>> {
    caller.charge(Class::AuthedRead)?;
    let found = caller.view.ids().find_user(id).await?;
    let found = found.or_unknown(error::UNKNOWN_USER)?;
    if caller.view.store().is_held(found).await? {
        return Err(error::UNKNOWN_USER.into());
    }
    let user = caller.view.user(found).await?;
    user.map(Json).or_unknown(error::UNKNOWN_USER)
}

async fn own_guilds(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    let guild = caller.view.guild_with_counts().await?;
    let own = caller.view.ids().user(caller.view.bot()).await?;
    Ok(Json(json!([{
        "id": guild.id, "name": guild.name, "icon": guild.icon, "banner": null,
        "owner": guild.owner_id == own,
        "permissions": caller.view.own_permissions().await?.to_string(),
        "features": guild.features,
        "approximate_member_count": guild.approximate_member_count,
        "approximate_presence_count": guild.approximate_presence_count,
    }])))
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Recipient {
    recipient_id: Snowflake,
}

/// Discord lists none for a bot either.
async fn no_private(caller: Caller) -> Answer<Json<[Channel; 0]>> {
    caller.charge(Class::AuthedRead)?;
    Ok(Json([]))
}

/// Whose number stands in the address is not looked at, as on Discord: old libraries write the
/// bot's own there.
async fn open_private(caller: Caller, request: Request) -> Answer<Json<Channel>> {
    let Recipient { recipient_id } = read_json(request).await?;
    let person = caller.view.ids().find_user(recipient_id).await?;
    let person = person.or_unknown(error::UNKNOWN_USER)?;
    let opened = caller
        .native
        .post::<Dm>(&format!("/dms/{person}"), &json!({}))
        .await;
    let opened = opened.or_unknown(error::UNKNOWN_USER)?;
    let channel = caller
        .view
        .store()
        .channel(ChannelId(opened.channel_id))
        .await?;
    let channel = channel.or_unknown(error::UNKNOWN_CHANNEL)?;
    Ok(Json(caller.view.channel(&channel).await?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_picture_comes_out_of_a_data_address() {
        assert_eq!(picture("data:image/png;base64,aGk="), Some(b"hi".to_vec()));
        assert_eq!(picture("data:image/png,hi"), None);
        assert_eq!(picture("https://example.org/a.png"), None);
    }
}
