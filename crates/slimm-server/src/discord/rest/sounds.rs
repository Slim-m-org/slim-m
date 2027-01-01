// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server's soundboard clips under Discord's name for them.

use axum::body::Body;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::{Deserialize, Deserializer};
use serde_json::{Value, json};
use slimm_discord::emoji::PartialEmoji;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::{Kind, Snowflake};
use uuid::Uuid;

use super::caller::{At, Caller};
use super::users::picture as file_in;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::{Refusal, segment};
use crate::discord::view::native_reaction;
use crate::http::soundboard::{NOT_IN_CALL, SOUNDBOARD_OFF};
use crate::ids::UserId;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    let one = get(read).patch(change).delete(remove);
    Router::new()
        .route("/guilds/{guild}/soundboard-sounds", get(list).post(create))
        .route("/guilds/{guild}/soundboard-sounds/{sound}", one)
        .route("/channels/{channel}/send-soundboard-sound", post(play))
}

#[derive(Deserialize)]
struct Clip {
    id: Uuid,
    name: String,
    uploader_id: Option<Uuid>,
    emoji: Option<String>,
    volume: f64,
}

/// `volume` is read and left out: each listener sets their own here.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Asked {
    name: Option<String>,
    sound: Option<String>,
    #[serde(deserialize_with = "present")]
    emoji_id: Option<Option<Snowflake>>,
    #[serde(deserialize_with = "present")]
    emoji_name: Option<Option<String>>,
}

fn present<'de, D, T>(from: D) -> Result<Option<Option<T>>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::deserialize(from).map(Some)
}

impl Asked {
    /// The clip's emoji as the native route takes it; the outer `None` leaves it as it is.
    async fn emoji(&self, caller: &Caller) -> Answer<Option<Option<String>>> {
        if self.emoji_id.is_none() && self.emoji_name.is_none() {
            return Ok(None);
        }
        let asked = PartialEmoji {
            id: self.emoji_id.flatten().filter(|id| id.0 != 0),
            name: self.emoji_name.clone().flatten(),
            animated: false,
        };
        if asked.id.is_none() && asked.name.is_none() {
            return Ok(Some(None));
        }
        let known = caller.view.usable_emoji().await?;
        let found = native_reaction(&asked, &known).or_unknown(error::UNKNOWN_EMOJI)?;
        Ok(Some(Some(found)))
    }
}

async fn clips(caller: &Caller) -> Answer<Vec<Clip>> {
    Ok(caller.native.lookup().get("/soundboard").await?)
}

async fn shown(caller: &Caller, clip: Clip) -> Answer<Value> {
    let view = &caller.view;
    let emoji = match &clip.emoji {
        Some(key) => view.reaction_emoji(key).await?,
        None => PartialEmoji::default(),
    };
    let user = match clip.uploader_id {
        Some(id) => view.user(UserId(id)).await?,
        None => None,
    };
    // A custom emoji goes by its number alone.
    let emoji_name = emoji.name.filter(|_| emoji.id.is_none());
    let mut sound = json!({
        "sound_id": view.ids().out(Kind::Sound, clip.id).await?, "name": clip.name,
        "volume": clip.volume, "emoji_id": emoji.id, "emoji_name": emoji_name,
        "guild_id": view.guild_id().await?, "available": true,
    });
    if let Some(user) = user {
        sound["user"] = json!(user);
    }
    Ok(sound)
}

/// One clip of this server.
async fn find(caller: &Caller, guild: Snowflake, id: Snowflake) -> Answer<Clip> {
    caller.guild(guild).await?;
    let found = caller.view.ids().find(Kind::Sound, id).await?;
    let found = found.or_unknown(error::UNKNOWN_SOUND)?;
    let clip = clips(caller).await?.into_iter().find(|one| one.id == found);
    clip.or_unknown(error::UNKNOWN_SOUND)
}

/// Puts the reason where Discord does: at the field when it is about one.
fn refused(refusal: Refusal) -> Fault {
    match refusal.status {
        StatusCode::NOT_FOUND => error::UNKNOWN_SOUND.into(),
        StatusCode::CONFLICT | StatusCode::BAD_REQUEST => {
            let field = match refusal.code.as_deref() {
                Some("unusable_name" | "name_taken") => "name",
                _ => "sound",
            };
            FieldErrors::one(field, "BASE_TYPE_BAD_VALUE", refusal.error).into()
        }
        _ => refusal.into(),
    }
}

async fn list(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    let mut items = Vec::new();
    for clip in clips(&caller).await? {
        items.push(shown(&caller, clip).await?);
    }
    Ok(Json(json!({"items": items})))
}

async fn read(caller: Caller, At((guild, id)): At<(Snowflake, Snowflake)>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    let clip = find(&caller, guild, id).await?;
    shown(&caller, clip).await.map(Json)
}

async fn create(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<Value>)> {
    caller.guild(guild).await?;
    let asked: Asked = read_json(request).await?;
    let sound = asked.sound.as_deref().and_then(file_in);
    let sound =
        sound.ok_or_else(|| FieldErrors::one("sound", "BASE_TYPE_BAD_VALUE", "Invalid sound"))?;
    let name = asked.name.as_deref().unwrap_or_default();
    let mut path = format!("/soundboard?name={}", segment(name));
    if let Some(Some(emoji)) = asked.emoji(&caller).await? {
        path.push_str(&format!("&emoji={}", segment(&emoji)));
    }
    let upload = Request::post(path).body(Body::from(sound));
    let upload = upload.map_err(|error| Fault::Broken(error.into()))?;
    let made = caller.native.raw(upload).await.map_err(refused)?;
    let made: Clip = serde_json::from_slice(&made).map_err(anyhow::Error::from)?;
    Ok((StatusCode::CREATED, Json(shown(&caller, made).await?)))
}

async fn change(
    caller: Caller,
    At((guild, id)): At<(Snowflake, Snowflake)>,
    request: Request,
) -> Answer<Json<Value>> {
    let clip = find(&caller, guild, id).await?;
    let asked: Asked = read_json(request).await?;
    // The same name again when nothing else is asked, so that the right to change it still counts.
    let mut body = json!({"name": asked.name.as_deref().unwrap_or(&clip.name)});
    if let Some(emoji) = asked.emoji(&caller).await? {
        body["emoji"] = json!(emoji);
    }
    let path = format!("/soundboard/{}", clip.id);
    let changed: Result<Clip, _> = caller.native.json(Method::PATCH, &path, Some(&body)).await;
    shown(&caller, changed.map_err(refused)?).await.map(Json)
}

async fn remove(caller: Caller, At((guild, id)): At<(Snowflake, Snowflake)>) -> Answer<StatusCode> {
    let clip = find(&caller, guild, id).await?;
    let path = format!("/soundboard/{}", clip.id);
    let done = caller.native.done(Method::DELETE, &path, None::<&()>).await;
    done.map_err(refused)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Played {
    sound_id: Snowflake,
    source_guild_id: Option<Snowflake>,
}

async fn play(caller: Caller, At(channel): At<Snowflake>, request: Request) -> Answer<StatusCode> {
    let channel = caller.channel(channel).await?.id;
    let asked: Played = read_json(request).await?;
    let guild = match asked.source_guild_id {
        Some(guild) => guild,
        None => caller.view.guild_id().await?,
    };
    let clip = find(&caller, guild, asked.sound_id).await?;
    let path = format!("/channels/{channel}/voice/soundboard/{}/play", clip.id);
    let done = caller.native.done(Method::POST, &path, None::<&()>).await;
    done.map_err(|refusal| {
        // Not a missing permission: no right a bot could be given would help.
        if refusal.code.as_deref() == Some(SOUNDBOARD_OFF) {
            return FieldErrors::one("sound_id", "BASE_TYPE_BAD_VALUE", refusal.error).into();
        }
        // Without voice set up there is no call to be in.
        let is_outside =
            refusal.error == NOT_IN_CALL || refusal.status == StatusCode::NOT_IMPLEMENTED;
        match is_outside {
            true => error::NOT_IN_VOICE.into(),
            false => refused(refusal),
        }
    })?;
    Ok(StatusCode::NO_CONTENT)
}
