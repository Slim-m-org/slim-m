// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Custom emoji. An application's own are those of the server's that its bot added: there is one
//! set of emoji here, and a message can only show one of that set.

use axum::body::Body;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::emoji::Emoji;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::caller::{At, Caller};
use super::users::picture;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::{Refusal, segment};
use crate::discord::view::View;
use crate::ids::EmojiId;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    let all = get(list).post(create);
    let one = get(read).patch(rename).delete(remove);
    let own = get(own_list).post(own_create);
    let own_one = get(own_read).patch(own_rename).delete(own_remove);
    Router::new()
        .route("/guilds/{guild}/emojis", all)
        .route("/guilds/{guild}/emojis/{emoji}", one)
        .route("/applications/{app}/emojis", own)
        .route("/applications/{app}/emojis/{emoji}", own_one)
}

/// Whose emoji an address is about.
#[derive(Clone, Copy)]
enum Shelf {
    Server(Snowflake),
    Application(Snowflake),
}

/// `roles` is read and left out: an emoji here is everybody's.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Asked {
    name: Option<String>,
    image: Option<String>,
}

#[derive(Deserialize)]
struct Made {
    id: Uuid,
}

impl Shelf {
    /// Refuses another server's number, and any application but the bot's own.
    async fn enter(self, caller: &Caller) -> Answer<()> {
        match self {
            Self::Server(id) => caller.guild(id).await,
            Self::Application(id) => match caller.view.ids().user(caller.view.bot()).await? == id {
                true => Ok(()),
                false => Err(error::UNKNOWN_APPLICATION.into()),
            },
        }
    }

    async fn all(self, view: &View) -> Answer<Vec<Emoji>> {
        let mut found = Vec::new();
        let bot = view.bot().to_string();
        for one in view.custom_emoji().await? {
            let is_own = one.uploader_id.as_deref() == Some(bot.as_str());
            if is_own || matches!(self, Self::Server(_)) {
                found.push(view.emoji_object(one).await?);
            }
        }
        Ok(found)
    }

    async fn list(self, caller: &Caller) -> Answer<Vec<Emoji>> {
        caller.charge(Class::AuthedRead)?;
        self.enter(caller).await?;
        self.all(&caller.view).await
    }

    async fn one(self, view: &View, id: Snowflake) -> Answer<Emoji> {
        let all = self.all(view).await?;
        let found = all.into_iter().find(|known| known.id == id);
        found.or_unknown(error::UNKNOWN_EMOJI)
    }

    /// One of them to change, with its native id.
    async fn target(self, caller: &Caller, id: Snowflake) -> Answer<(EmojiId, Emoji)> {
        self.enter(caller).await?;
        let shown = self.one(&caller.view, id).await?;
        let found = caller.view.ids().find_emoji(id).await?;
        Ok((found.or_unknown(error::UNKNOWN_EMOJI)?, shown))
    }

    async fn create(self, mut caller: Caller, request: Request) -> Answer<Json<Emoji>> {
        caller.charge(Class::BotEmoji)?;
        self.enter(&caller).await?;
        let asked: Asked = read_json(request).await?;
        let name = named(asked.name.as_deref())?;
        let image = asked.image.as_deref().and_then(picture);
        let image = image
            .ok_or_else(|| FieldErrors::one("image", "IMAGE_INVALID", "Invalid image data"))?;
        // The app's limits on size and number are the native route's to keep.
        caller.has_paid();
        let upload = Request::post(format!("/emoji?name={}", segment(name)));
        let upload = upload.body(Body::from(image));
        let upload = upload.map_err(|error| Fault::Broken(error.into()))?;
        let made = caller.native.raw(upload).await.map_err(refused)?;
        let made: Made = serde_json::from_slice(&made).map_err(anyhow::Error::from)?;
        self.shown(&caller, EmojiId(made.id)).await
    }

    async fn rename(self, caller: Caller, id: Snowflake, request: Request) -> Answer<Json<Emoji>> {
        let (emoji, current) = self.target(&caller, id).await?;
        let asked: Asked = read_json(request).await?;
        // Without a name only `roles` can be meant; the same name again still asks for the right.
        let name = named(Some(asked.name.as_deref().unwrap_or(&current.name)))?;
        let (path, body) = (format!("/emoji/{emoji}"), json!({"name": name}));
        let done = caller.native.done(Method::PATCH, &path, Some(&body)).await;
        done.map_err(refused)?;
        self.shown(&caller, emoji).await
    }

    async fn remove(self, caller: Caller, id: Snowflake) -> Answer<StatusCode> {
        let (emoji, _) = self.target(&caller, id).await?;
        let path = format!("/emoji/{emoji}");
        let done = caller.native.done(Method::DELETE, &path, None::<&()>).await;
        done.map_err(refused)?;
        Ok(StatusCode::NO_CONTENT)
    }

    /// An emoji as it is after a change, for a view that has not looked before it.
    async fn shown(self, caller: &Caller, emoji: EmojiId) -> Answer<Json<Emoji>> {
        let view = caller.look_again();
        let id = view.ids().emoji(emoji).await?;
        self.one(&view, id).await.map(Json)
    }
}

fn named(name: Option<&str>) -> Answer<&str> {
    let name = name.unwrap_or_default();
    let mut wrong = FieldErrors::default();
    wrong.length("name", name, 1, 32);
    wrong.done()?;
    Ok(name)
}

/// Puts the reason beside the field it is about, as Discord does.
fn refused(refusal: Refusal) -> Fault {
    let field = match refusal.code.as_deref() {
        Some("full") => return error::TOO_MANY_EMOJI.into(),
        Some("unusable_name" | "name_taken" | "builtin_name") => "name",
        Some("empty" | "too_large" | "unsupported_type" | "too_many_pixels") => "image",
        _ if refusal.status == StatusCode::NOT_FOUND => return error::UNKNOWN_EMOJI.into(),
        _ => return refusal.into(),
    };
    FieldErrors::one(field, "BASE_TYPE_BAD_VALUE", refusal.error).into()
}

type One = (Snowflake, Snowflake);

async fn list(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Vec<Emoji>>> {
    Shelf::Server(guild).list(&caller).await.map(Json)
}

async fn create(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<Emoji>)> {
    let made = Shelf::Server(guild).create(caller, request).await?;
    Ok((StatusCode::CREATED, made))
}

async fn read(caller: Caller, At((guild, id)): At<One>) -> Answer<Json<Emoji>> {
    caller.charge(Class::AuthedRead)?;
    Shelf::Server(guild).enter(&caller).await?;
    Shelf::Server(guild).one(&caller.view, id).await.map(Json)
}

async fn rename(caller: Caller, At((guild, id)): At<One>, request: Request) -> Answer<Json<Emoji>> {
    Shelf::Server(guild).rename(caller, id, request).await
}

async fn remove(caller: Caller, At((guild, id)): At<One>) -> Answer<StatusCode> {
    Shelf::Server(guild).remove(caller, id).await
}

async fn own_list(caller: Caller, At(app): At<Snowflake>) -> Answer<Json<Value>> {
    let items = Shelf::Application(app).list(&caller).await?;
    Ok(Json(json!({"items": items})))
}

async fn own_create(
    caller: Caller,
    At(app): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<Emoji>)> {
    let made = Shelf::Application(app).create(caller, request).await?;
    Ok((StatusCode::CREATED, made))
}

async fn own_read(caller: Caller, At((app, id)): At<One>) -> Answer<Json<Emoji>> {
    caller.charge(Class::AuthedRead)?;
    Shelf::Application(app).enter(&caller).await?;
    Shelf::Application(app)
        .one(&caller.view, id)
        .await
        .map(Json)
}

async fn own_rename(
    caller: Caller,
    At((app, id)): At<One>,
    request: Request,
) -> Answer<Json<Emoji>> {
    Shelf::Application(app).rename(caller, id, request).await
}

async fn own_remove(caller: Caller, At((app, id)): At<One>) -> Answer<StatusCode> {
    Shelf::Application(app).remove(caller, id).await
}
