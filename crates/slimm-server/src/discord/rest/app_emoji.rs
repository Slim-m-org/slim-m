// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The emoji of the bot's own application. They need no right, as on Discord: only this bot
//! writes with them, and people are not offered them. See `store/bot_emoji.rs`.

use axum::extract::Request;
use axum::http::StatusCode;
use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_discord::emoji::Emoji;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use super::emoji::{Asked, named};
use crate::discord::Discord;
use crate::discord::compose::{read_json, read_pictures};
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::emoji::AddError;
use crate::http::bot_emoji::{self, Refused};
use crate::ids::EmojiId;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    let one = get(read).patch(rename).delete(remove);
    Router::new()
        .route("/applications/{app}/emojis", get(list).post(create))
        .route("/applications/{app}/emojis/{emoji}", one)
}

/// Refuses any application but the bot's own.
async fn enter(caller: &Caller, app: Snowflake) -> Answer<()> {
    match caller.view.ids().user(caller.view.bot()).await? == app {
        true => Ok(()),
        false => Err(error::UNKNOWN_APPLICATION.into()),
    }
}

/// A name as Discord takes it. It is kept as the bot writes it, capitals too.
fn checked(name: Option<&str>) -> Answer<&str> {
    let name = named(name)?;
    let is_plain = |c: char| c.is_ascii_alphanumeric() || c == '_';
    match name.chars().all(is_plain) {
        true => Ok(name),
        false => {
            let said = "String value did not match validation regex.";
            Err(FieldErrors::one("name", "STRING_TYPE_REGEX", said).into())
        }
    }
}

/// Puts the reason beside the field it is about, as Discord does.
fn refused(refused: Refused, name: &str) -> Fault {
    let picture = |code, said: &str| FieldErrors::one("image", code, said).into();
    match refused {
        Refused::NoRoom | Refused::Busy => error::OVERLOADED.into(),
        Refused::Picture(AddError::Full) => error::TOO_MANY_EMOJI.into(),
        Refused::Picture(AddError::NameTaken) => {
            let said = format!(
                "An emoji named {name} already exists for this application. \
                 Applications can not have duplicate emoji names."
            );
            FieldErrors::one("name", "APPLICATION_EMOJI_NAME_ALREADY_TAKEN", said).into()
        }
        Refused::Picture(AddError::TooLarge) => picture(
            "BINARY_TYPE_MAX_SIZE",
            "File cannot be larger than 1024.0 kb.",
        ),
        Refused::Picture(AddError::Storage(error)) => error.into(),
        Refused::Picture(_) => picture("IMAGE_INVALID", "Invalid image data"),
    }
}

type One = (Snowflake, Snowflake);

async fn find(caller: &Caller, id: Snowflake) -> Answer<Emoji> {
    let own = caller.view.own_emoji().await?;
    let found = own.into_iter().find(|known| known.id == id);
    found.or_unknown(error::UNKNOWN_EMOJI)
}

/// The native id of one of them, and its name.
async fn target(caller: &Caller, (app, id): One) -> Answer<(EmojiId, String)> {
    caller.charge(Class::Write)?;
    enter(caller, app).await?;
    let known = find(caller, id).await?;
    let found = caller.view.ids().find_emoji(id).await?;
    Ok((found.or_unknown(error::UNKNOWN_EMOJI)?, known.name))
}

/// An emoji as it is after a change, for a view that has not looked before it.
async fn shown(mut caller: Caller, emoji: EmojiId) -> Answer<Json<Emoji>> {
    caller.view = caller.look_again();
    let id = caller.view.ids().emoji(emoji).await?;
    find(&caller, id).await.map(Json)
}

async fn list(caller: Caller, At(app): At<Snowflake>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    enter(&caller, app).await?;
    Ok(Json(json!({"items": caller.view.own_emoji().await?})))
}

async fn create(
    caller: Caller,
    At(app): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<Emoji>)> {
    caller.charge(Class::BotOwnEmoji)?;
    enter(&caller, app).await?;
    let asked: Asked = read_pictures(request).await?;
    let own = (caller.view.bot(), checked(asked.name.as_deref())?);
    let image = asked.image()?;
    let (discord, refused) = (&caller.discord, |why| refused(why, own.1));
    // Only now: two processes of one bot put up the same set, and half of it is refused here.
    let free = bot_emoji::may_add(&discord.app, own).await;
    free.map_err(refused)?;
    let native = &caller.native;
    native.charge_beside(discord, Class::BotOwnEmojiHourly)?;
    let made = bot_emoji::add(&discord.app, own, image).await;
    let made = made.map_err(refused)?;
    Ok((StatusCode::CREATED, shown(caller, made).await?))
}

async fn read(caller: Caller, At((app, id)): At<One>) -> Answer<Json<Emoji>> {
    caller.charge(Class::AuthedRead)?;
    enter(&caller, app).await?;
    find(&caller, id).await.map(Json)
}

async fn rename(caller: Caller, At(at): At<One>, request: Request) -> Answer<Json<Emoji>> {
    let (emoji, current) = target(&caller, at).await?;
    let asked: Asked = read_json(request).await?;
    let name = checked(Some(asked.name.as_deref().unwrap_or(&current)))?;
    if name != current {
        let (app, bot) = (&caller.discord.app, caller.view.bot());
        let renamed = bot_emoji::rename(app, bot, (emoji, name)).await;
        if !renamed.map_err(|why| refused(why, name))? {
            return Err(error::UNKNOWN_EMOJI.into());
        }
    }
    shown(caller, emoji).await
}

async fn remove(caller: Caller, At(at): At<One>) -> Answer<StatusCode> {
    let (emoji, _) = target(&caller, at).await?;
    bot_emoji::remove(&caller.discord.app, caller.view.bot(), emoji).await?;
    Ok(StatusCode::NO_CONTENT)
}
