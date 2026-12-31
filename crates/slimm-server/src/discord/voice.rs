// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bots in calls. The sound goes through a bridge, a process of its own; what is here says who
//! may be in which call. See docs/discord-compat/voice.md.
//!
//! - [`change`] answers a bot that joins, changes or leaves a call.
//! - [`bridge`] follows one call: it tells the bridge what the bot may do, and keeps that true.
//! - [`pipe`] takes a bot's voice connection and passes it to the bridge.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::gateway::VoiceAsk;
use slimm_discord::ids::Snowflake;
use tokio::sync::{Notify, watch};

use super::native::Native;
use super::origin::Origin;
use super::view::View;
use crate::ids::{ChannelId, UserId};

mod bridge;
mod pipe;

pub(crate) use pipe::{from_root, router};

/// How long a bot may take to open its voice connection before asking again starts anew.
const TO_CONNECT: Duration = Duration::from_secs(5);

/// How far a call is with the bridge.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Starting,
    Up,
    Over,
}

/// One bot in one call.
pub(crate) struct Call {
    pub(crate) channel: ChannelId,
    bot: UserId,
    /// The session that asked for the call. Eris shows the bridge this one, not the one in the
    /// voice state, so both have to be the same.
    pub(crate) session: String,
    /// What the bot shows on its voice connection. It is the only thing that lets it in there.
    token: Mutex<String>,
    since: Instant,
    /// Muted and deafened, as the bot itself last said.
    own: Mutex<(bool, bool)>,
    /// Woken when something about the call changed here.
    changed: Notify,
    /// Set when the bot leaves or goes to another call.
    leaving: watch::Sender<Option<Leaving>>,
    phase: watch::Sender<Phase>,
    connections: AtomicUsize,
    attempts: AtomicU32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Leaving {
    Left,
    /// To another call: the old connection stays open until the bot heard of the new one.
    Moved,
}

impl Call {
    fn new((bot, session): (UserId, &str), channel: ChannelId, own: (bool, bool)) -> Self {
        Self {
            channel,
            bot,
            session: session.to_owned(),
            token: Mutex::new(crate::auth::generate_secret()),
            since: Instant::now(),
            own: Mutex::new(own),
            changed: Notify::new(),
            leaving: watch::Sender::new(None),
            phase: watch::Sender::new(Phase::Starting),
            connections: AtomicUsize::new(0),
            attempts: AtomicU32::new(0),
        }
    }

    fn token(&self) -> String {
        let token = self.token.lock().unwrap_or_else(PoisonError::into_inner);
        token.clone()
    }

    /// Makes the token that the bot has useless, for a call that is set up anew.
    fn change_token(&self) {
        let mut token = self.token.lock().unwrap_or_else(PoisonError::into_inner);
        *token = crate::auth::generate_secret();
        self.attempts.store(0, Ordering::Relaxed);
    }

    pub(crate) fn own_state(&self) -> (bool, bool) {
        *self.own.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn set_own_state(&self, own: (bool, bool)) {
        *self.own.lock().unwrap_or_else(PoisonError::into_inner) = own;
        self.changed.notify_one();
    }

    fn leave(&self, how: Leaving) {
        self.leaving.send_replace(Some(how));
    }

    /// Whether the bot is on this call's voice connection, or just about to be.
    fn is_held(&self) -> bool {
        self.connections.load(Ordering::Relaxed) > 0
            || self.since.elapsed() < TO_CONNECT
            || *self.phase.borrow() == Phase::Starting
    }
}

/// The call each bot is in. One each, as on Discord.
#[derive(Default)]
pub(crate) struct Calls(Mutex<HashMap<UserId, Arc<Call>>>);

impl Calls {
    fn all(&self) -> MutexGuard<'_, HashMap<UserId, Arc<Call>>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) fn of(&self, bot: UserId) -> Option<Arc<Call>> {
        self.all().get(&bot).cloned()
    }

    fn put(&self, call: Arc<Call>) -> Option<Arc<Call>> {
        self.all().insert(call.bot, call)
    }

    fn by_token(&self, token: &str) -> Option<Arc<Call>> {
        let all = self.all();
        all.values()
            .find(|call| same(&call.token(), token))
            .cloned()
    }

    /// Forgets a call, unless the bot is in another one by now. Whether it was this one.
    fn forget(&self, call: &Arc<Call>) -> bool {
        let mut all = self.all();
        let is_current = all.get(&call.bot).is_some_and(|now| Arc::ptr_eq(now, call));
        if is_current {
            all.remove(&call.bot);
        }
        is_current
    }
}

/// Compares two secrets without telling by the time taken how much of them agrees.
fn same(a: &str, b: &str) -> bool {
    let differing = a
        .bytes()
        .zip(b.bytes())
        .fold(0, |all, (x, y)| all | (x ^ y));
    a.len() == b.len() && differing == 0
}

/// An event for the bot that asked.
type Told = (&'static str, Value);

/// The native answer to a request for a call.
#[derive(Deserialize)]
struct Ticket {
    url: String,
    token: String,
}

/// Lets a bot into a call, out of it, or changes what it said about itself.
///
/// Whether it may is the native route's answer. A refusal is told as Discord tells it: not at all.
pub(crate) async fn change(
    view: &View,
    native: &Native,
    (origin, session): (&Origin, &str),
    asked: VoiceAsk,
) -> anyhow::Result<Vec<Told>> {
    let discord = &view.discord;
    let bot = native.ctx().user_id;
    let guild = view.guild_id().await?;
    let Some(settings) = discord.app.voice.bridge().cloned() else {
        return Ok(Vec::new());
    };
    if number(&asked.guild_id) != Some(guild) {
        return Ok(Vec::new());
    }
    let current = discord.calls.of(bot);
    if asked.channel_id.is_null() {
        let Some(call) = current else {
            return Ok(Vec::new());
        };
        let state = view.voice_state(bot, None).await;
        // Together, or the call takes itself for one that broke and tells the bot once more.
        call.leave(Leaving::Left);
        discord.calls.forget(&call);
        let state = state?;
        return Ok(vec![("VOICE_STATE_UPDATE", state)]);
    }
    let wanted = match number(&asked.channel_id) {
        Some(id) => view.ids().find_channel(id).await?,
        None => None,
    };
    let Some(channel) = wanted else {
        return Ok(Vec::new());
    };
    let own = (asked.self_mute, asked.self_deaf);
    let is_same = |call: &Arc<Call>| call.channel == channel && call.session == session;
    if let Some(call) = current.filter(|call| is_same(call) && call.is_held()) {
        call.set_own_state(own);
        let state = view.voice_state(bot, Some(channel)).await?;
        return Ok(vec![("VOICE_STATE_UPDATE", state)]);
    }
    let path = format!("/channels/{channel}/voice/token");
    let ticket = match native.post::<Ticket>(&path, &json!({})).await {
        Ok(ticket) => ticket,
        Err(refusal) => {
            tracing::debug!(%refusal, %channel, "a bot was not let into a call");
            return Ok(Vec::new());
        }
    };
    let call = Arc::new(Call::new((bot, session), channel, own));
    let token = call.token();
    if let Some(old) = discord.calls.put(call.clone()) {
        old.leave(Leaving::Moved);
    }
    let user = view.ids().user(bot).await?;
    let start = json!({
        "op": "start", "user": user.to_string(), "guild": guild.to_string(),
        "session": session, "token": token,
        "livekit_url": settings.livekit_url.as_ref().unwrap_or(&ticket.url),
        "livekit_token": ticket.token,
    });
    let state = view.voice_state(bot, Some(channel)).await?;
    let server = server_update(&token, guild, origin);
    crate::blocking::detached(bridge::follow(
        discord.clone(),
        native.lookup(),
        call,
        start,
    ));
    Ok(vec![
        ("VOICE_STATE_UPDATE", state),
        ("VOICE_SERVER_UPDATE", server),
    ])
}

/// Where a bot opens the voice connection of its call, and what lets it in there.
pub(crate) fn server_update(token: &str, guild: Snowflake, origin: &Origin) -> Value {
    json!({"token": token, "guild_id": guild, "endpoint": origin.voice()})
}

fn number(value: &Value) -> Option<Snowflake> {
    match value {
        Value::Number(number) => number.as_u64().map(Snowflake),
        value => Snowflake::parse(value.as_str()?),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    fn call(bot: u128, channel: u128) -> Arc<Call> {
        let (bot, channel) = (Uuid::from_u128(bot), Uuid::from_u128(channel));
        Arc::new(Call::new(
            (UserId(bot), "s"),
            ChannelId(channel),
            (false, false),
        ))
    }

    #[test]
    fn a_token_opens_only_its_own_call() {
        let calls = Calls::default();
        let (one, two) = (call(1, 9), call(2, 9));
        calls.put(one.clone());
        calls.put(two.clone());
        assert!(Arc::ptr_eq(&calls.by_token(&two.token()).unwrap(), &two));
        assert!(calls.by_token("").is_none());
        assert!(calls.by_token(&one.token()[1..]).is_none());
        assert_ne!(one.token(), two.token());
        let before = one.token();
        one.change_token();
        assert!(calls.by_token(&before).is_none());
    }

    #[test]
    fn an_old_call_that_ends_does_not_take_the_new_one_along() {
        let calls = Calls::default();
        let (old, new) = (call(1, 8), call(1, 9));
        calls.put(old.clone());
        assert!(calls.put(new.clone()).is_some());
        assert!(calls.by_token(&old.token()).is_none());
        assert!(!calls.forget(&old));
        assert!(calls.of(new.bot).is_some());
        assert!(calls.forget(&new));
        assert!(calls.of(new.bot).is_none());
    }
}
