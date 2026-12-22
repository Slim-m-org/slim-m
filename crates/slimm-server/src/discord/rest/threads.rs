// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Starting threads and forum posts.
//!
//! A public thread hangs off a message, as natively; one started without a message gets one
//! that says its name. A private thread has no native counterpart, so it is a channel of its
//! own beside the one it belongs to, which only those see who are let in by name.

use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::post;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::{
    ANNOUNCEMENT_THREAD, Channel as WireChannel, FORUM, PRIVATE_THREAD, PUBLIC_THREAD, TEXT,
};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::message::{FLAG_COMPONENTS_V2, MessageBody};
use uuid::Uuid;

use super::caller::{At, Caller};
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::channel_extras::{ChannelExtras, ThreadExtra, plain_name};
use crate::discord::compose::{Draft, draft, read, read_json};
use crate::discord::extras::SentText;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::Refusal;
use crate::ids::{ChannelId, MessageId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{Channel, ChannelOverwrite};

const NAME_MAX: usize = 100;
const SLOW_MODE_MAX: i64 = 21_600;
const CONTENT_MAX: usize = 2000;
/// The rests Discord knows before a thread is put away. Here none is by itself.
const RESTS: [i64; 4] = [60, 1440, 4320, 10_080];

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route(
            "/channels/{channel}/messages/{message}/threads",
            post(from_message),
        )
        .route("/channels/{channel}/threads", post(create))
}

/// A thread the bot is shown.
pub(super) struct Thread {
    pub(super) channel: Channel,
    pub(super) shown: WireChannel,
}

impl Thread {
    pub(super) async fn at(caller: &Caller, id: Snowflake) -> Answer<Self> {
        match Spot::at(caller, id).await? {
            Spot::Thread(channel) => Self::of(caller, channel).await,
            _ => Err(error::WRONG_CHANNEL_TYPE.into()),
        }
    }

    pub(super) async fn of(caller: &Caller, channel: Channel) -> Answer<Self> {
        let shown = caller.view.channel(&channel).await?;
        Ok(Self { channel, shown })
    }

    pub(super) fn is_private(&self) -> bool {
        self.channel.parent_message_id.is_none()
    }

    /// Whose name the parts are kept under that only bots know.
    pub(super) fn key(&self) -> ChannelId {
        let message = self.channel.parent_message_id;
        message.map_or(self.channel.id, |message| ChannelId(message.0))
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Wanted {
    name: Option<String>,
    #[serde(rename = "type")]
    kind: Option<u8>,
    auto_archive_duration: Option<i64>,
    rate_limit_per_user: Option<i64>,
    invitable: Option<bool>,
    message: Option<MessageBody>,
}

impl Wanted {
    fn check(&self) -> Answer<&str> {
        let mut wrong = FieldErrors::default();
        match &self.name {
            Some(name) => check_name(&mut wrong, name),
            None => wrong.required("name"),
        }
        check_rest(&mut wrong, self.auto_archive_duration);
        check_slow_mode(&mut wrong, self.rate_limit_per_user);
        wrong.done()?;
        Ok(self.name.as_deref().unwrap_or_default())
    }

    fn extra(&self, caller: &Caller, name: &str, native_name: &str) -> ThreadExtra {
        ThreadExtra {
            name: Some(SentText::new(name, native_name)),
            owner: Some(caller.view.bot().0),
            rest_minutes: self.auto_archive_duration,
            ..ThreadExtra::default()
        }
    }
}

/// One with nothing in it that can be shown is refused like an empty one.
pub(super) fn check_name(wrong: &mut FieldErrors, name: &str) {
    let seen = if plain_name(name).is_empty() {
        ""
    } else {
        name
    };
    wrong.length("name", seen, 1, NAME_MAX);
}

pub(super) fn check_rest(wrong: &mut FieldErrors, minutes: Option<i64>) {
    if minutes.is_some_and(|minutes| !RESTS.contains(&minutes)) {
        let said = "Value must be one of {60, 1440, 4320, 10080}.";
        wrong.add("auto_archive_duration", "BASE_TYPE_CHOICES", said);
    }
}

pub(super) fn check_slow_mode(wrong: &mut FieldErrors, seconds: Option<i64>) {
    if seconds.is_some_and(|seconds| !(0..=SLOW_MODE_MAX).contains(&seconds)) {
        let said = format!("int value should be between 0 and {SLOW_MODE_MAX}.");
        wrong.add("rate_limit_per_user", "NUMBER_TYPE_MAX", said);
    }
}

/// The new thread as the bot that made it sees it.
async fn made(caller: &Caller, id: ChannelId) -> Answer<WireChannel> {
    let view = caller.look_again();
    let channel = view.store().channel(id).await?;
    let channel = channel.or_unknown(error::UNKNOWN_CHANNEL)?;
    let mut shown = view.channel(&channel).await?;
    shown.member = view.own_place(&channel).await?;
    Ok(shown)
}

async fn from_message(
    caller: Caller,
    At((channel, message)): At<(Snowflake, Snowflake)>,
    request: Request,
) -> Answer<(StatusCode, Json<WireChannel>)> {
    let spot = Spot::at(&caller, channel).await?;
    let channel = hangs_in(&caller, spot).await?;
    let message = caller.message(message).await?;
    let wanted: Wanted = read_json(request).await?;
    let name = wanted.check()?;
    let found = caller.view.read_message(channel.id.0, message.0).await?;
    let found = found.or_unknown(error::UNKNOWN_MESSAGE)?;
    if found.thread_channel_id.is_some() {
        caller.charge(Class::Write)?;
        return Err(error::HAS_THREAD.into());
    }
    let extra = wanted.extra(&caller, name, "");
    let thread = open(&caller, (channel.id, message), extra).await?;
    settle(&caller, thread).await?;
    Ok((StatusCode::CREATED, Json(made(&caller, thread).await?)))
}

/// Only text channels and forums have threads, as there.
async fn hangs_in(caller: &Caller, spot: Spot) -> Answer<Channel> {
    let shown = spot.show(&caller.view).await?;
    match spot {
        Spot::Channel(channel) if matches!(shown.kind, TEXT | FORUM) => Ok(channel),
        _ => Err(error::WRONG_CHANNEL_TYPE.into()),
    }
}

fn not_opened(refusal: Refusal) -> Fault {
    match refusal.status {
        StatusCode::BAD_REQUEST => error::TOO_MANY_THREADS.into(),
        StatusCode::NOT_FOUND => error::UNKNOWN_MESSAGE.into(),
        _ => refusal.into(),
    }
}

/// Opens the native thread on a message of the channel.
async fn open(
    caller: &Caller,
    (channel, message): (ChannelId, MessageId),
    extra: ThreadExtra,
) -> Answer<ChannelId> {
    #[derive(Deserialize)]
    struct Opened {
        id: Uuid,
    }
    let extras = ChannelExtras {
        thread: Some(extra),
        ..ChannelExtras::default()
    };
    // Before the thread, so the live event already has its name.
    let (store, key) = (caller.view.store(), ChannelId(message.0));
    let kept = extras.write();
    store
        .set_discord_channel_extras(key, kept.as_deref())
        .await?;
    let path = format!("/channels/{channel}/messages/{message}/thread");
    let opened = caller.native.post::<Opened>(&path, &json!({})).await;
    match opened {
        Ok(opened) => Ok(ChannelId(opened.id)),
        Err(refusal) => {
            store.set_discord_channel_extras(key, None).await?;
            Err(not_opened(refusal))
        }
    }
}

/// Puts the bot in the thread it made. A slow mode of its own no thread has here.
async fn settle(caller: &Caller, thread: ChannelId) -> Answer<()> {
    let path = format!("/channels/{thread}/thread-members/{}", caller.view.bot());
    let native = caller.native.lookup();
    Ok(native.done(Method::PUT, &path, None::<&()>).await?)
}

async fn create(
    caller: Caller,
    At(channel): At<Snowflake>,
    request: Request,
) -> Answer<(StatusCode, Json<Value>)> {
    let spot = Spot::at(&caller, channel).await?;
    let is_forum = spot.show(&caller.view).await?.kind == FORUM;
    let channel = hangs_in(&caller, spot).await?;
    let through = (&caller.discord, &caller.native);
    let (mut wanted, files) = read::<Wanted>(request, through, channel.id).await?;
    let name = wanted.check()?.to_owned();
    if is_forum {
        let Some(body) = wanted.message.take() else {
            let mut wrong = FieldErrors::default();
            wrong.required("message");
            return Err(wrong.into());
        };
        let draft = titled(&caller, channel.id, &name, (body, files)).await?;
        let sent = caller.bot().send(channel.id, draft, None).await?;
        let place = (channel.id, MessageId(sent.id));
        let thread = open(&caller, place, wanted.extra(&caller, &name, "")).await?;
        settle(&caller, thread).await?;
        let mut shown = serde_json::to_value(made(&caller, thread).await?).unwrap_or_default();
        shown["message"] = json!(caller.view.message(sent).await?);
        return Ok((StatusCode::CREATED, Json(shown)));
    }
    let thread = match wanted.kind.unwrap_or(PRIVATE_THREAD) {
        PRIVATE_THREAD => private(&caller, &channel, &wanted, &name).await?,
        PUBLIC_THREAD => {
            let body = MessageBody {
                content: Some(name.clone()),
                allowed_mentions: serde_json::from_value(json!({"parse": []})).ok(),
                ..MessageBody::default()
            };
            let draft = draft(&caller.view, channel.id, body, Vec::new()).await?;
            let sent = caller.bot().send(channel.id, draft, None).await?;
            let place = (channel.id, MessageId(sent.id));
            let thread = open(&caller, place, wanted.extra(&caller, &name, "")).await?;
            settle(&caller, thread).await?;
            thread
        }
        ANNOUNCEMENT_THREAD => return Err(error::WRONG_CHANNEL_TYPE.into()),
        _ => {
            let said = format!("Value must be one of {{{PUBLIC_THREAD}, {PRIVATE_THREAD}}}.");
            return Err(FieldErrors::one("type", "BASE_TYPE_CHOICES", said).into());
        }
    };
    let shown = serde_json::to_value(made(&caller, thread).await?).unwrap_or_default();
    Ok((StatusCode::CREATED, Json(shown)))
}

/// A forum post's first message. People see no title here, so it stands above the text; bots
/// read back what was sent.
async fn titled(
    caller: &Caller,
    channel: ChannelId,
    name: &str,
    (mut body, files): (MessageBody, Vec<crate::discord::compose::Uploaded>),
) -> Answer<Draft> {
    let sent = body.content.clone().unwrap_or_default();
    let with_title = format!("**{name}**\n{sent}");
    let fits = with_title.chars().count() <= CONTENT_MAX && !body.has_flag(FLAG_COMPONENTS_V2);
    if !fits {
        return draft(&caller.view, channel, body, files).await;
    }
    // An empty post is refused for what it is, not saved by its title.
    let is_empty = draft_is_empty(&body, files.is_empty());
    if is_empty {
        return Err(error::EMPTY_MESSAGE.into());
    }
    body.content = Some(with_title);
    let mut draft = draft(&caller.view, channel, body, files).await?;
    let native = draft.content.clone().unwrap_or_default();
    draft.extras.keep_text(&sent, &native);
    Ok(draft)
}

fn draft_is_empty(body: &MessageBody, no_files: bool) -> bool {
    let text = body.content.as_deref().unwrap_or_default();
    let no_embeds = body.embed.is_none() && body.embeds.as_ref().is_none_or(Vec::is_empty);
    let no_components = body.components.as_ref().is_none_or(Vec::is_empty);
    text.trim().is_empty() && no_embeds && no_components && no_files
}

/// A channel only its members see: nobody else is let in, whoever is denied something by name
/// or by a role in the channel it belongs to is denied it here, and the bot is its first member.
async fn private(
    caller: &Caller,
    under: &Channel,
    wanted: &Wanted,
    name: &str,
) -> Answer<ChannelId> {
    let store = caller.view.store();
    let everyone = store.everyone_role_id().await?;
    let rows = store.channel_overwrites(under.id).await?;
    let bot = caller.view.bot().0;
    let mut first = vec![
        json!({"kind": "role", "id": everyone, "allow": 0,
            "deny": Permissions::VIEW_CHANNEL.bits()}),
        json!({"kind": "member", "id": bot, "allow": own_rights(caller).await?.bits(), "deny": 0}),
    ];
    let denied = |row: &ChannelOverwrite| row.deny.remove(Permissions::VIEW_CHANNEL);
    for row in rows {
        let is_own = Some(row.target_id) == everyone || row.target_id == bot;
        if !is_own && denied(&row) != Permissions::NONE {
            let deny = denied(&row).bits();
            first.push(json!({"kind": row.target_type, "id": row.target_id,
                "allow": 0, "deny": deny}));
        }
    }
    let native_name = plain_name(name);
    let extras = ChannelExtras {
        thread: Some(ThreadExtra {
            under: Some(under.id.0),
            invitable: Some(wanted.invitable.unwrap_or(true)),
            ..wanted.extra(caller, name, &native_name)
        }),
        ..ChannelExtras::default()
    };
    let id = ChannelId(Uuid::now_v7());
    let kept = extras.write();
    store
        .set_discord_channel_extras(id, kept.as_deref())
        .await?;
    let body = json!({
        "id": id.to_string(),
        "name": native_name,
        "kind": "text",
        "category_id": under.category_id.map(|id| id.to_string()),
        "slow_mode_seconds": wanted.rate_limit_per_user.unwrap_or(0),
        "overwrites": first,
    });
    let made = caller
        .native
        .done(Method::POST, "/channels", Some(&body))
        .await;
    if let Err(refusal) = made {
        store.set_discord_channel_extras(id, None).await?;
        return Err(refusal.into());
    }
    Ok(id)
}

/// Natively nobody gives themselves by name what not everybody has.
async fn own_rights(caller: &Caller) -> Answer<Permissions> {
    let roles = caller.view.roles().await?;
    let everyone = roles.iter().find(|role| role.is_everyone);
    let writes = everyone.is_some_and(|role| role.permissions.contains(Permissions::SEND_MESSAGES));
    Ok(match writes {
        true => Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES),
        false => Permissions::VIEW_CHANNEL,
    })
}
