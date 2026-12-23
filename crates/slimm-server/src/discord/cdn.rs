// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, avatars and emoji at the addresses libraries expect, without a token.
//!
//! Discord's files are open to whoever has the link. Ours are not, so a link is
//! signed for one bot and for one to two days, and is checked again when it is used: a
//! bot that lost sight of the channel gets nothing. The file of a private answer needs that bot's
//! token as well. Pictures carry a keyed hash
//! in their address, so only somebody who was shown the person can load them.

mod default_avatar;
mod pointed;

pub(crate) use default_avatar::drawn as stand_in;
pub(crate) use pointed::{point_at_own, point_layout_at_own};

use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::extract::{Path, Query, State};
use axum::http::header::{AUTHORIZATION, RANGE};
use axum::http::{HeaderMap, Request, StatusCode};
use axum::middleware::{Next, from_fn_with_state};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use base64::Engine as _;
use hmac::{Hmac, Mac};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::Discord;
use super::ids::Ids;
use super::native::{Native, segment};
use super::sign_in::sign_in;
use super::view::picture_hash;
use crate::http;
use crate::ids::{EmojiId, UserId};
use crate::store::now_ms;

const DAY_MS: i64 = 24 * 60 * 60 * 1000;

pub(crate) fn router(discord: &Discord) -> Router {
    Router::new()
        .route("/cdn/attachments/{channel}/{file}/{name}", get(attachment))
        .route("/cdn/avatars/{user}/{picture}", get(avatar))
        .route("/cdn/embed/avatars/{picture}", get(default_avatar::picture))
        .route("/cdn/emojis/{picture}", get(emoji))
        .route("/cdn/icons/{guild}/{picture}", get(icon))
        .route("/cdn/banners/{id}/{picture}", get(banner))
        .layer(from_fn_with_state(discord.clone(), limited))
        .with_state(discord.clone())
}

/// Holds each address to its share before anything is looked up.
async fn limited(State(discord): State<Discord>, request: Request<Body>, next: Next) -> Response {
    let (parts, body) = request.into_parts();
    match discord.admit_file(&parts) {
        Ok(()) => next.run(Request::from_parts(parts, body)).await,
        Err(refused) => refused.into_response(),
    }
}

/// A file's number: the time of its message, and bits from its content.
pub(crate) fn file_id(message: Uuid, hash: &str) -> Snowflake {
    let base = Snowflake::from_uuid(message).unwrap_or_default();
    let digest = Sha256::digest(hash.as_bytes());
    let low = u32::from_be_bytes([0, digest[0] & 0x3F, digest[1], digest[2]]);
    Snowflake((base.0 & !0x3F_FFFF) | u64::from(low))
}

pub(crate) fn base64(bytes: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(bytes)
}

/// One file on one message, for one reader.
pub(crate) struct FileLink<'a> {
    pub(crate) channel: Snowflake,
    pub(crate) id: Snowflake,
    pub(crate) name: &'a str,
    pub(crate) signature: Signed<'a>,
}

impl FileLink<'_> {
    pub(crate) fn signed_path(&self, key: &[u8; 32]) -> String {
        let (place, name) = (place(self.channel, self.id), segment(self.name));
        format!("{place}{name}?{}", self.signature.query(key))
    }
}

/// What every address of the file `id` on a message begins with.
pub(crate) fn place(channel: Snowflake, id: Snowflake) -> String {
    format!("/cdn/attachments/{channel}/{id}/")
}

/// The part of an address that is only good for one reader.
pub(crate) struct Signed<'a> {
    /// The native attachment id.
    pub(crate) hash: &'a str,
    pub(crate) reader: Uuid,
    /// Whether the address alone is not enough.
    pub(crate) private: bool,
}

impl Signed<'_> {
    pub(crate) fn query(&self, key: &[u8; 32]) -> String {
        // Until the end of tomorrow: the link stays the same all day, so caches work.
        let until = (now_ms() / DAY_MS + 2) * DAY_MS;
        format!(
            "ex={until:x}&is={}&a={}&hm={}{}",
            self.reader.simple(),
            self.hash,
            sign(key, (self.hash, self.private), self.reader, until),
            if self.private { "&p=1" } else { "" },
        )
    }
}

fn sign(key: &[u8; 32], (hash, private): (&str, bool), reader: Uuid, until: i64) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(if private { b"private file" } else { b"file" });
    mac.update(reader.as_bytes());
    mac.update(&until.to_be_bytes());
    mac.update(hash.as_bytes());
    crate::media::to_hex(&mac.finalize().into_bytes())
}

/// Compares without telling by its duration how much of a guess was right.
fn same(given: &str, right: &str) -> bool {
    Sha256::digest(given.as_bytes()) == Sha256::digest(right.as_bytes())
}

#[derive(Deserialize)]
struct Signature {
    /// Discord's own names: expires, issued to, and the signature.
    ex: String,
    is: Uuid,
    a: String,
    hm: String,
    /// Ours: there when the address alone is not enough.
    p: Option<u8>,
}

fn bot_token(headers: &HeaderMap) -> Option<&str> {
    let value = headers.get(AUTHORIZATION)?.to_str().ok()?;
    value.strip_prefix("Bot ").map(str::trim)
}

async fn attachment(
    State(discord): State<Discord>,
    Path(_place): Path<(String, String, String)>,
    Query(link): Query<Signature>,
    headers: HeaderMap,
) -> Response {
    let Ok(key) = discord.app.store.discord_key().await else {
        return StatusCode::INTERNAL_SERVER_ERROR.into_response();
    };
    let until = i64::from_str_radix(&link.ex, 16).unwrap_or(0);
    let is_private = link.p.is_some();
    if until < now_ms() || !same(&link.hm, &sign(&key, (&link.a, is_private), link.is, until)) {
        return StatusCode::NOT_FOUND.into_response();
    }
    let store = &discord.app.store;
    let reader = match is_private {
        true => sign_in(store, bot_token(&headers).unwrap_or_default()).await,
        false => store.live_bot_session(UserId(link.is)).await,
    };
    let reader = reader.ok().flatten();
    let Some(reader) = reader.filter(|reader| reader.user_id.0 == link.is) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let mut request = Request::get(format!("/attachments/{}", segment(&link.a)));
    if let Some(range) = headers.get(RANGE) {
        request = request.header(RANGE, range);
    }
    let Ok(request) = request.body(Body::empty()) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let native = Native::new(discord.native.clone(), reader, Arc::default());
    native.respond(request).await
}

/// `hash.png?size=128` as the hash alone.
fn stem(picture: &str) -> &str {
    let name = picture.split_once('.').map_or(picture, |(name, _)| name);
    name.strip_prefix("a_").unwrap_or(name)
}

/// The person at an address, if its hash is the one of the picture they have now, and since when.
async fn pictured(
    discord: &Discord,
    what: &str,
    user: &str,
    picture: &str,
) -> Option<(UserId, i64)> {
    let store = &discord.app.store;
    let id = Snowflake::parse(user)?;
    let id = Ids(store).find_user(id).await.ok()??;
    let person = store.user_profile(id).await.ok()??;
    let changed = match what {
        "banner" => person.banner_updated_at?,
        _ => person.avatar_updated_at?,
    };
    let key = store.discord_key().await.ok()?;
    same(stem(picture), &picture_hash(&key, what, id.0, changed)).then_some((id, changed))
}

async fn avatar(
    State(discord): State<Discord>,
    Path((user, picture)): Path<(String, String)>,
) -> Response {
    match pictured(&discord, "avatar", &user, &picture).await {
        Some((id, _)) => http::avatar_of(&discord.app, id).await.into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

/// Since when the server has this picture, if `picture` is the address a bot was given for it.
async fn is_ours(discord: &Discord, what: &str, picture: &str) -> anyhow::Result<Option<i64>> {
    let store = &discord.app.store;
    let landing = store.space_landing().await?;
    let changed = match what {
        "icon" => landing.icon_updated_at,
        _ => landing.banner_updated_at,
    };
    let key = store.discord_key().await?;
    Ok(changed.filter(|at| same(stem(picture), &picture_hash(&key, what, Uuid::nil(), *at))))
}

async fn icon(
    State(discord): State<Discord>,
    Path((_guild, picture)): Path<(String, String)>,
) -> Response {
    match is_ours(&discord, "icon", &picture).await {
        Ok(Some(_)) => http::space_icon_image(&discord.app).await.into_response(),
        _ => StatusCode::NOT_FOUND.into_response(),
    }
}

/// Pictures of people and of the server share one address, as there.
async fn banner(
    State(discord): State<Discord>,
    Path((id, picture)): Path<(String, String)>,
) -> Response {
    if let Some((id, _)) = pictured(&discord, "banner", &id, &picture).await {
        return http::banner_of(&discord.app, id).await.into_response();
    }
    match is_ours(&discord, "banner", &picture).await {
        Ok(Some(_)) => http::space_banner_image(&discord.app).await.into_response(),
        _ => StatusCode::NOT_FOUND.into_response(),
    }
}

/// Emoji are the same for everybody here and drawn in every message, so the id is enough.
async fn emoji(State(discord): State<Discord>, Path(picture): Path<String>) -> Response {
    let store = &discord.app.store;
    let found = match Snowflake::parse(stem(&picture)) {
        Some(id) => Ids(store).find_emoji(id).await.ok().flatten(),
        None => None,
    };
    match found {
        Some(EmojiId(id)) => http::emoji_image(&discord.app, EmojiId(id))
            .await
            .into_response(),
        None => StatusCode::NOT_FOUND.into_response(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_files_number_sorts_with_its_message() {
        let message = Uuid::now_v7();
        let id = file_id(message, "ab");
        assert_eq!(
            id.unix_ms(),
            Snowflake::from_uuid(message).unwrap().unix_ms()
        );
        assert_eq!(id, file_id(message, "ab"));
        assert_ne!(id, file_id(message, "cd"));
    }

    #[test]
    fn a_signature_covers_the_reader_the_file_and_the_time() {
        let (key, reader) = ([1; 32], Uuid::now_v7());
        let right = sign(&key, ("ab", false), reader, 5);
        assert!(same(&right, &sign(&key, ("ab", false), reader, 5)));
        for other in [
            sign(&[2; 32], ("ab", false), reader, 5),
            sign(&key, ("ab", true), reader, 5),
            sign(&key, ("ac", false), reader, 5),
            sign(&key, ("ab", false), Uuid::now_v7(), 5),
            sign(&key, ("ab", false), reader, 6),
        ] {
            assert!(!same(&right, &other));
        }
    }

    #[test]
    fn a_pictures_name_may_carry_a_format() {
        assert_eq!(stem("abc.webp"), "abc");
        assert_eq!(stem("a_abc.gif"), "abc");
        assert_eq!(stem("abc"), "abc");
    }
}
