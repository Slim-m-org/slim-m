// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making, changing and deleting channels and categories.

use std::collections::HashMap;

use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::{patch, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::{CATEGORY, Channel as WireChannel, FORUM, TEXT, VOICE};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::caller::{At, Caller, present};
use super::channel_order::{self, Move};
use super::overwrites;
use super::spot::Spot;
use super::thread_edit;
use super::threads::Thread;
use crate::discord::Discord;
use crate::discord::channel_extras::{ChannelExtras, plain_name, text_name};
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::{Native, Refusal};
use crate::ids::{ChannelCategoryId, ChannelId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{Channel, VOICE_CHANNEL_KIND};

const NAME_MAX: usize = 100;
const TOPIC_MAX: usize = 1024;
const FORUM_TOPIC_MAX: usize = 4096;
const SLOW_MODE_MAX: i64 = 21_600;
const USER_LIMIT_MAX: i64 = 99;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/guilds/{guild}/channels", post(create))
        .route("/channels/{channel}", patch(edit).delete(delete))
}

/// What slim-m has no counterpart for (bitrate, region, tags and the like) is left out, and
/// the reply shows what holds instead.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Wanted {
    #[serde(deserialize_with = "slimm_discord::loose::maybe_text")]
    name: Option<String>,
    #[serde(rename = "type")]
    kind: Option<u8>,
    #[serde(deserialize_with = "present")]
    topic: Option<Option<String>>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    nsfw: Option<bool>,
    #[serde(deserialize_with = "slimm_discord::loose::cut_number")]
    rate_limit_per_user: Option<i64>,
    #[serde(deserialize_with = "slimm_discord::loose::cut_number")]
    user_limit: Option<i64>,
    #[serde(deserialize_with = "slimm_discord::loose::cut_number")]
    position: Option<i64>,
    #[serde(deserialize_with = "present")]
    parent_id: Option<Option<Snowflake>>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    lock_permissions: Option<bool>,
    permission_overwrites: Option<Vec<overwrites::Asked>>,
    #[serde(flatten)]
    thread: thread_edit::Wanted,
}

impl Wanted {
    fn check(&self, kind: u8) -> Answer<()> {
        let mut wrong = FieldErrors::default();
        if let Some(name) = &self.name {
            wrong.length("name", name, 1, NAME_MAX);
        }
        if let Some(Some(topic)) = &self.topic {
            let most = if kind == FORUM {
                FORUM_TOPIC_MAX
            } else {
                TOPIC_MAX
            };
            wrong.length("topic", topic, 0, most);
        }
        let numbers = [
            (
                "rate_limit_per_user",
                self.rate_limit_per_user,
                SLOW_MODE_MAX,
            ),
            ("user_limit", self.user_limit, USER_LIMIT_MAX),
        ];
        for (field, value, most) in numbers {
            if value.is_some_and(|value| value > most) {
                let said = format!("int value should be less than or equal to {most}.");
                wrong.add(field, "NUMBER_TYPE_MAX", said);
            } else if value.is_some_and(|value| value < 0) {
                let said = "int value should be greater than or equal to 0.";
                wrong.add(field, "NUMBER_TYPE_MIN", said);
            }
        }
        Ok(wrong.done()?)
    }

    /// The name as it is stored; one with nothing in it that can be shown is refused.
    fn name(&self, kind: u8) -> Answer<Option<String>> {
        let Some(name) = &self.name else {
            return Ok(None);
        };
        let name = match kind {
            TEXT | FORUM => text_name(name),
            _ => plain_name(name),
        };
        if name.is_empty() {
            let mut wrong = FieldErrors::default();
            wrong.length("name", "", 1, NAME_MAX);
            wrong.done()?;
        }
        Ok(Some(name))
    }
}

/// Slim-m has text, voice and categories, and forums that bots make out of text channels. The
/// others are refused as on any server that is not a community.
fn known_kind(kind: u8) -> Answer<u8> {
    match kind {
        TEXT | VOICE | CATEGORY | FORUM => Ok(kind),
        _ => {
            let said = format!("Value must be one of {{{TEXT}, {VOICE}, {CATEGORY}, {FORUM}}}.");
            Err(FieldErrors::one("type", "BASE_TYPE_CHOICES", said).into())
        }
    }
}

fn required_name() -> Fault {
    let mut wrong = FieldErrors::default();
    wrong.required("name");
    wrong.into()
}

/// The last channel stays: it is where everybody lands.
fn refused(refusal: Refusal) -> Fault {
    match refusal.status {
        StatusCode::CONFLICT => error::REQUIRED_CHANNEL.into(),
        StatusCode::NOT_FOUND => error::UNKNOWN_CHANNEL.into(),
        _ => refusal.into(),
    }
}

async fn create(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<WireChannel>)> {
    caller.charge(Class::Write)?;
    caller.guild(guild).await?;
    let wanted: Wanted = read_json(request).await?;
    let kind = known_kind(wanted.kind.unwrap_or(TEXT))?;
    wanted.check(kind)?;
    let name = wanted.name(kind)?.ok_or_else(required_name)?;
    manages_channels(&caller).await?;
    let made = match kind {
        CATEGORY => create_category(&caller, &wanted, &name).await?,
        _ => create_channel(&caller, &wanted, kind, &name).await?,
    };
    caller.after_its_event().await;
    Ok((StatusCode::CREATED, Json(made)))
}

/// Asked before anything is kept beside a channel, which no native route would refuse.
pub(super) async fn manages_channels(caller: &Caller) -> Answer<()> {
    let (store, bot) = (caller.view.store(), caller.view.bot());
    let rights = store.base_permissions(bot).await?;
    match rights.contains(Permissions::MANAGE_CHANNELS) {
        true => Ok(()),
        false => Err(error::MISSING_PERMISSIONS.into()),
    }
}

/// The overwrites asked for; none at all means those of the category, as there.
async fn first_overwrites(caller: &Caller, wanted: &Wanted) -> Answer<Option<Vec<Value>>> {
    match wanted.permission_overwrites.as_deref() {
        None | Some([]) => Ok(None),
        Some(asked) => Ok(Some(overwrites::first(caller, asked).await?)),
    }
}

/// Takes back what was made when the rest of the request is refused, or a bot that asks again
/// would have two of them.
async fn unmake(native: &Native, address: &str) {
    if let Err(refused) = native.done(Method::DELETE, address, None::<&()>).await {
        tracing::warn!(status = %refused.status, "a place made in part stays");
    }
}

async fn create_category(caller: &Caller, wanted: &Wanted, name: &str) -> Answer<WireChannel> {
    let id = ChannelCategoryId(Uuid::now_v7());
    let mut body = json!({"id": id.to_string(), "name": name});
    if let Some(rows) = first_overwrites(caller, wanted).await? {
        body["overwrites"] = json!(rows);
    }
    let free = caller.native.lookup();
    free.done(Method::POST, "/categories", Some(&body)).await?;
    if let Some(position) = wanted.position {
        let to = Move {
            position: Some(position),
            ..Move::default()
        };
        let moved = channel_order::move_categories(caller, HashMap::from([(id, to)])).await;
        if let Err(refused) = moved {
            let address = format!("/categories/{id}");
            unmake(&free, &address).await;
            return Err(refused);
        }
    }
    let view = caller.look_again();
    let made = view.store().category(id).await?;
    let made = made.or_unknown(error::UNKNOWN_CHANNEL)?;
    Ok(view.category(&made).await?)
}

async fn create_channel(
    caller: &Caller,
    wanted: &Wanted,
    kind: u8,
    name: &str,
) -> Answer<WireChannel> {
    let id = ChannelId(Uuid::now_v7());
    let voice = kind == VOICE;
    let parent = channel_order::category(caller, wanted.parent_id.flatten()).await?;
    let mut body = json!({
        "id": id.to_string(),
        "name": name,
        "kind": if voice { "voice" } else { "text" },
        "category_id": parent.map(|id| id.to_string()),
        "slow_mode_seconds": wanted.rate_limit_per_user.unwrap_or(0),
    });
    if let Some(rows) = first_overwrites(caller, wanted).await? {
        body["overwrites"] = json!(rows);
    }
    let mut extras = ChannelExtras {
        nsfw: wanted.nsfw == Some(true),
        forum: kind == FORUM,
        ..ChannelExtras::default()
    };
    match (&wanted.topic, voice) {
        (Some(Some(topic)), false) => body["topic"] = json!(extras.keep_topic(topic)),
        (_, true) => body["user_limit"] = json!(wanted.user_limit.unwrap_or(0)),
        _ => {}
    }
    // Before the channel, so the live event already finds it.
    let store = caller.view.store();
    let extras = extras.write();
    if extras.is_some() {
        store
            .set_discord_channel_extras(id, extras.as_deref())
            .await?;
    }
    let free = caller.native.lookup();
    let made = free.done(Method::POST, "/channels", Some(&body)).await;
    if let Err(refusal) = made {
        store.set_discord_channel_extras(id, None).await?;
        return Err(refusal.into());
    }
    if let Some(position) = wanted.position {
        let to = Move {
            position: Some(position),
            ..Move::default()
        };
        let moved = channel_order::move_channels(caller, HashMap::from([(id, to)])).await;
        if let Err(refused) = moved {
            let address = format!("/channels/{id}");
            unmake(&free, &address).await;
            return Err(refused);
        }
    }
    let view = caller.look_again();
    let made = view.store().channel(id).await?;
    let made = made.or_unknown(error::UNKNOWN_CHANNEL)?;
    Ok(view.channel(&made).await?)
}

/// Several changes in one request are made one after another; a refusal leaves those before it.
async fn edit(
    caller: Caller,
    At(id): At<Snowflake>,
    request: Request,
) -> Answer<Json<WireChannel>> {
    caller.charge(Class::Write)?;
    let spot = Spot::at(&caller, id).await?;
    let wanted: Wanted = read_json(request).await?;
    let native = caller.native.lookup();
    match &spot {
        Spot::Category(category) => {
            wanted.check(CATEGORY)?;
            let name = wanted.name(CATEGORY)?;
            manages_channels(&caller).await?;
            if let Some(asked) = &wanted.permission_overwrites {
                overwrites::replace(&caller, &native, &spot, asked).await?;
            }
            if let Some(name) = name.filter(|name| *name != category.name) {
                let body = json!({"name": name});
                let address = spot.address();
                let done = native.done(Method::PATCH, &address, Some(&body)).await;
                done.or_unknown(error::UNKNOWN_CHANNEL)?;
            }
            if wanted.position.is_some_and(|to| to != category.position) {
                let to = Move {
                    position: wanted.position,
                    ..Move::default()
                };
                let moves = HashMap::from([(category.id, to)]);
                channel_order::move_categories(&caller, moves).await?;
            }
        }
        Spot::Channel(channel) => edit_channel(&caller, &native, &spot, channel, &wanted).await?,
        Spot::Thread(channel) => {
            let thread = Thread::of(&caller, channel.clone()).await?;
            let change = thread_edit::Change {
                name: wanted.name.as_deref(),
                slow_mode: wanted.rate_limit_per_user,
                own: &wanted.thread,
            };
            thread_edit::edit(&caller, &thread, &change).await?;
        }
        Spot::Private(_) => return Err(error::WRONG_CHANNEL_TYPE.into()),
    }
    Ok(Json(spot.show_now(&caller).await?))
}

async fn edit_channel(
    caller: &Caller,
    native: &Native,
    spot: &Spot,
    channel: &Channel,
    wanted: &Wanted,
) -> Answer<()> {
    let shown = spot.show(&caller.view).await?;
    wanted.check(shown.kind)?;
    // Only between text and announcements may a channel change, and there are none of those here.
    if wanted.kind.is_some_and(|kind| kind != shown.kind) {
        let said = format!("Value must be one of {{{}}}.", shown.kind);
        return Err(FieldErrors::one("type", "BASE_TYPE_CHOICES", said).into());
    }
    let name = wanted.name(shown.kind)?;
    let parent = match wanted.parent_id {
        Some(parent) => Some(channel_order::category(caller, parent).await?),
        None => None,
    };
    manages_channels(caller).await?;
    // Who may see it first: that is the change most often refused.
    if let Some(asked) = &wanted.permission_overwrites {
        overwrites::replace(caller, native, spot, asked).await?;
    }
    let change = Change {
        name: name.filter(|name| *name != channel.name),
        voice: channel.kind == VOICE_CHANNEL_KIND,
        wanted,
    };
    change.write(caller, native, channel).await?;
    let to = Move {
        position: wanted.position.filter(|to| *to != channel.position),
        parent: parent.filter(|to| *to != channel.category_id),
        sync: wanted.lock_permissions == Some(true),
    };
    if to.position.is_some() || to.parent.is_some() || to.sync {
        let moves = HashMap::from([(channel.id, to)]);
        channel_order::move_channels(caller, moves).await?;
    }
    Ok(())
}

/// What changes in the channel itself.
struct Change<'a> {
    name: Option<String>,
    voice: bool,
    wanted: &'a Wanted,
}

impl Change<'_> {
    async fn write(self, caller: &Caller, native: &Native, channel: &Channel) -> Answer<()> {
        let store = caller.view.store();
        let old = store.discord_channel_extras(channel.id).await?;
        let mut extras = ChannelExtras::read(old.as_deref());
        let mut body = json!({});
        if let Some(name) = self.name {
            body["name"] = json!(name);
        }
        if let Some(seconds) = self.wanted.rate_limit_per_user {
            body["slow_mode_seconds"] = json!(seconds);
        }
        if let (Some(limit), true) = (self.wanted.user_limit, self.voice) {
            body["user_limit"] = json!(limit);
        }
        if let (Some(topic), false) = (&self.wanted.topic, self.voice) {
            body["topic"] = json!(extras.keep_topic(topic.as_deref().unwrap_or_default()));
        }
        if let Some(nsfw) = self.wanted.nsfw {
            extras.nsfw = nsfw;
        }
        let extras = extras.write();
        let kept_differs = extras != old;
        if kept_differs && body == json!({}) {
            // The same name again: it changes nothing and tells everybody to look.
            body["name"] = json!(channel.name);
        }
        if body == json!({}) {
            return Ok(());
        }
        if kept_differs {
            store
                .set_discord_channel_extras(channel.id, extras.as_deref())
                .await?;
        }
        let address = format!("/channels/{}", channel.id);
        let done = native.done(Method::PATCH, &address, Some(&body)).await;
        if let Err(refusal) = done {
            if kept_differs {
                store
                    .set_discord_channel_extras(channel.id, old.as_deref())
                    .await?;
            }
            return Err(refusal).or_unknown(error::UNKNOWN_CHANNEL);
        }
        Ok(())
    }
}

/// A category's channels stay and move out of it. A private conversation is only put away
/// there and comes back with the next message, so here it stays where it is.
async fn delete(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<WireChannel>> {
    caller.charge(Class::Write)?;
    let spot = Spot::at(&caller, id).await?;
    let gone = spot.show(&caller.view).await?;
    if !matches!(spot, Spot::Private(_)) {
        let native = caller.native.lookup();
        let address = spot.address();
        let done = native.done(Method::DELETE, &address, None::<&()>).await;
        done.map_err(refused)?;
        caller.after_its_event().await;
    }
    Ok(Json(gone))
}
