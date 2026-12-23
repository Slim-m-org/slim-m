// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server's custom emoji. A bot's own are in [`super::app_emoji`].

use axum::body::Body;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use slimm_discord::emoji::Emoji;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::caller::{At, Caller};
use super::users::picture;
use crate::discord::Discord;
use crate::discord::compose::{read_json, read_pictures};
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::{Refusal, segment};
use crate::ids::EmojiId;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    let all = get(list).post(create);
    let one = get(read).patch(rename).delete(remove);
    Router::new()
        .route("/guilds/{guild}/emojis", all)
        .route("/guilds/{guild}/emojis/{emoji}", one)
}

/// `roles` is read and left out: an emoji here is everybody's.
#[derive(Default, Deserialize)]
#[serde(default)]
pub(super) struct Asked {
    pub(super) name: Option<String>,
    image: Option<String>,
}

#[derive(Deserialize)]
struct Made {
    id: Uuid,
}

impl Asked {
    pub(super) fn image(&self) -> Answer<Vec<u8>> {
        let image = self.image.as_deref().and_then(picture);
        Ok(
            image
                .ok_or_else(|| FieldErrors::one("image", "IMAGE_INVALID", "Invalid image data"))?,
        )
    }
}

pub(super) fn named(name: Option<&str>) -> Answer<&str> {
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

async fn find(caller: &Caller, id: Snowflake) -> Answer<Emoji> {
    let all = caller.view.all_emoji().await?;
    let found = all.into_iter().find(|known| known.id == id);
    found.or_unknown(error::UNKNOWN_EMOJI)
}

/// One of them to change, with its native id.
async fn target(caller: &Caller, (guild, id): One) -> Answer<(EmojiId, Emoji)> {
    caller.guild(guild).await?;
    let shown = find(caller, id).await?;
    let found = caller.view.ids().find_emoji(id).await?;
    Ok((found.or_unknown(error::UNKNOWN_EMOJI)?, shown))
}

/// An emoji as it is after a change, for a view that has not looked before it.
async fn shown(mut caller: Caller, emoji: EmojiId) -> Answer<Json<Emoji>> {
    caller.view = caller.look_again();
    let id = caller.view.ids().emoji(emoji).await?;
    find(&caller, id).await.map(Json)
}

async fn list(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Vec<Emoji>>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    Ok(Json(caller.view.all_emoji().await?))
}

async fn create(
    mut caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<Emoji>)> {
    caller.charge(Class::BotEmoji)?;
    caller.guild(guild).await?;
    let asked: Asked = read_pictures(request).await?;
    let name = named(asked.name.as_deref())?;
    let image = asked.image()?;
    // The app's limits on size and number are the native route's to keep.
    caller.has_paid();
    let upload = Request::post(format!("/emoji?name={}", segment(name)));
    let upload = upload.body(Body::from(image));
    let upload = upload.map_err(|error| Fault::Broken(error.into()))?;
    let made = caller.native.raw(upload).await.map_err(refused)?;
    let made: Made = serde_json::from_slice(&made).map_err(anyhow::Error::from)?;
    Ok((StatusCode::CREATED, shown(caller, EmojiId(made.id)).await?))
}

async fn read(caller: Caller, At((guild, id)): At<One>) -> Answer<Json<Emoji>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    find(&caller, id).await.map(Json)
}

async fn rename(caller: Caller, At(at): At<One>, request: Request) -> Answer<Json<Emoji>> {
    let (emoji, current) = target(&caller, at).await?;
    let asked: Asked = read_json(request).await?;
    // Without a name only `roles` can be meant; the same name again still asks for the right.
    let name = named(Some(asked.name.as_deref().unwrap_or(&current.name)))?;
    let (path, body) = (format!("/emoji/{emoji}"), json!({"name": name}));
    let done = caller.native.done(Method::PATCH, &path, Some(&body)).await;
    done.map_err(refused)?;
    shown(caller, emoji).await
}

async fn remove(caller: Caller, At(at): At<One>) -> Answer<StatusCode> {
    let (emoji, _) = target(&caller, at).await?;
    let path = format!("/emoji/{emoji}");
    let done = caller.native.done(Method::DELETE, &path, None::<&()>).await;
    done.map_err(refused)?;
    Ok(StatusCode::NO_CONTENT)
}
