// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What administrators see of the link, and what they can decide while it runs.

use std::sync::atomic::Ordering;
use std::time::Instant;

use slimm_discord::ids::Snowflake;

use super::{Held, Links, NONE, Options, Refusal, brake, channels, notes, open_link};
use crate::ids::{ChannelId, MessageId};
use crate::state::AppState;
use crate::store::discord_link::{Aside, Link, LinkState, LinkedChannel, Mode, Side};

/// So many of what was set aside are listed.
const ASIDE_SHOWN: i64 = 50;

/// Which way something goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Way {
    FromDiscord,
    ToDiscord,
}

impl From<Way> for Side {
    fn from(way: Way) -> Self {
        match way {
            Way::FromDiscord => Self::Discord,
            Way::ToDiscord => Self::Here,
        }
    }
}

/// Something that did not get to Discord and is tried again later.
#[derive(Debug, Clone)]
pub struct AsideStatus {
    pub channel: ChannelId,
    pub message: MessageId,
    pub why: String,
    pub since: i64,
}

#[derive(Debug, Clone)]
pub struct ChannelStatus {
    pub id: ChannelId,
    pub there: Option<Snowflake>,
    /// replies, in or off; both and out only where a test allows them.
    pub mode: &'static str,
    pub closed_in: Option<String>,
    pub closed_out: Option<String>,
    pub problem: Option<String>,
}

/// The link as an administrator sees it. The token is nowhere in it.
#[derive(Debug, Clone)]
pub struct Status {
    /// waiting, ready, running, paused or ended.
    pub state: &'static str,
    pub bot_name: String,
    pub guild: Option<(Snowflake, String)>,
    pub space: String,
    pub is_settled: bool,
    pub code: Option<(String, u64)>,
    /// The page on which the owner of the Discord server agrees, and until when it opens. In
    /// place of the code where the bot is the one of the host.
    pub ask: Option<(String, i64)>,
    /// Where the owner of the Discord server lets the bot in, while that is still to be done.
    pub invite: Option<String>,
    pub options: Options,
    pub problem: Option<String>,
    /// What a channel does that joins from now on.
    pub mode: &'static str,
    /// The bot belongs to whoever hosts this Space.
    pub is_hosted: bool,
    /// Everything that was missed is read, and what is said appears at once.
    pub is_live: bool,
    /// Channels and threads in which something is still to be read.
    pub catching_up: usize,
    /// False while Discord does not answer.
    pub is_reachable: bool,
    /// When the newest message came from Discord that is here.
    pub last_message_at: Option<i64>,
    /// Messages that wait to go to Discord, and since when the oldest does.
    pub waiting: i64,
    pub waiting_since: Option<i64>,
    /// Channels and threads the slow second look is through with, of all.
    pub looked_through: usize,
    pub to_look_through: usize,
    /// Too many deletes came at once, and wait for an administrator.
    pub is_held_in: bool,
    pub is_held_out: bool,
    /// How many deletes that are, from Discord and to it.
    pub held_in: i64,
    pub held_out: i64,
    /// How many deletes would be lost if the link ended now, held or only waiting.
    pub undone_in: i64,
    pub undone_out: i64,
    /// Messages of which the link still has to take something back there.
    pub to_take_back: i64,
    /// Messages said here since the link began that never go there.
    pub kept_here: i64,
    /// Only deletes that were held back still cross, and then the link is over.
    pub is_ending: bool,
    /// Messages left out because another bridge had them from here.
    pub left_out: i64,
    /// How much is set aside, and the newest of it.
    pub set_aside: i64,
    pub aside: Vec<AsideStatus>,
    pub channels: Vec<ChannelStatus>,
    pub created_at: i64,
    pub ended_at: Option<i64>,
}

impl From<Aside> for AsideStatus {
    fn from(aside: Aside) -> Self {
        Self {
            channel: aside.channel,
            message: aside.message,
            why: aside.why,
            since: aside.since,
        }
    }
}

impl From<LinkedChannel> for ChannelStatus {
    fn from(channel: LinkedChannel) -> Self {
        Self {
            id: channel.id,
            there: channel.snowflake,
            mode: channel.mode.as_str(),
            closed_in: channel.closed_in,
            closed_out: channel.closed_out,
            problem: channel.problem,
        }
    }
}

impl Links {
    pub(super) async fn shown(&self, state: &AppState) -> Result<Status, Refusal> {
        self.status(state).await?.ok_or(NONE)
    }

    /// The link that goes on, or else the last one.
    pub async fn status(&self, state: &AppState) -> anyhow::Result<Option<Status>> {
        let store = &state.store;
        let Some(link) = store.latest_discord_link().await? else {
            return Ok(None);
        };
        let (code, is_live, is_silent, to_read) = {
            // One that is signing in holds this for a while; nobody waits for that.
            let live = self.0.live.try_lock();
            let live = live.as_ref().ok().and_then(|live| live.as_ref());
            let live = live.filter(|live| live.id == link.id);
            let job = live.and_then(|live| live.job.as_ref());
            let is_silent = job.is_some_and(|job| job.source.is_silent());
            let is_live = job.is_some_and(|job| *job.live.borrow()) && !is_silent;
            let to_read = job.map_or(0, |job| job.to_read.load(Ordering::Relaxed));
            let code = live.and_then(|live| live.code.clone());
            // One that stopped by itself has said why, and signs in again after a while.
            let is_away =
                job.is_none() && link.state == LinkState::Running && link.problem.is_some();
            (code, is_live, is_silent || is_away, to_read)
        };
        let code = code.and_then(|(code, until)| {
            let left = until.checked_duration_since(Instant::now())?;
            Some((code, left.as_secs()))
        });
        let (ask, no_trip) = self.asked(state, &link).await;
        let backlog = store.discord_backlog().await?;
        let channels = store.discord_link_channels().await?;
        let is_waiting = link.state == LinkState::Waiting;
        let (held_in, held_out) = store.held_discord_deletes().await?;
        let (undone_in, undone_out) = store.undone_discord_deletes().await?;
        let (set_aside, aside) = store.set_aside(ASIDE_SHOWN).await?;
        Ok(Some(Status {
            state: match link.state {
                // It goes on as soon as the gate of the host knows.
                LinkState::Ready if link.is_hosted => LinkState::Running.as_str(),
                state => state.as_str(),
            },
            guild: link
                .guild_id
                .map(|id| (Snowflake(id as u64), link.guild_name)),
            code: code.filter(|_| is_waiting),
            ask: ask.map(|page| (page.url, page.until)),
            invite: (is_waiting && !link.is_hosted)
                .then(|| crate::discord::import::invite(link.bot_id)),
            options: serde_json::from_str(&link.options).unwrap_or_default(),
            mode: link.mode.as_str(),
            is_hosted: link.is_hosted,
            is_live,
            catching_up: to_read.max(channels.iter().filter(|c| c.behind_to.is_some()).count()),
            is_reachable: !is_silent,
            last_message_at: link.last_message_at,
            waiting: backlog.messages,
            waiting_since: backlog.oldest,
            looked_through: channels.iter().filter(|c| c.is_swept).count(),
            to_look_through: channels.iter().filter(|c| c.snowflake.is_some()).count(),
            is_held_in: link.held_in,
            is_held_out: link.held_out,
            held_in,
            held_out,
            undone_in,
            undone_out,
            to_take_back: store.strays_on_discord().await?,
            kept_here: store.kept_from_discord_since(link.created_at).await?,
            is_ending: link.is_ending,
            left_out: link.repeats,
            set_aside,
            aside: aside.into_iter().map(Into::into).collect(),
            channels: channels
                .into_iter()
                // One that is to stay here is nothing of the link.
                .filter(|c| c.parent.is_none() && (c.snowflake.is_some() || !c.is_shut))
                .map(Into::into)
                .collect(),
            bot_name: link.bot_name,
            is_settled: self.0.address.as_deref() == Some(link.space.as_str()),
            space: link.space,
            problem: link.problem.or(no_trip.map(str::to_owned)),
            created_at: link.created_at,
            ended_at: link.ended_at,
        }))
    }

    pub fn is_mode(&self, name: &str) -> bool {
        self.mode_of(name).is_ok()
    }

    /// A direction by its name. Everything from here to Discord is for tests only.
    fn mode_of(&self, name: &str) -> Result<Mode, Refusal> {
        const UNKNOWN: Refusal = Refusal::Conflict("mode must be replies, in or off");
        let mode = Mode::parse(name).map_err(|_| UNKNOWN)?;
        match mode.carries_all() && !self.0.config.carries_all {
            true => Err(UNKNOWN),
            false => Ok(mode),
        }
    }

    pub(super) async fn set_mode_of_all(
        &self,
        state: &AppState,
        link: &Link,
        mode: &str,
    ) -> Result<(), Refusal> {
        let mode = self.mode_of(mode)?;
        if mode == Mode::Off || mode == Mode::Out {
            return Err(Refusal::Conflict(
                "pause the sync, or leave single channels out",
            ));
        }
        let store = &state.store;
        store.set_discord_link_mode_of_all(link.id, mode).await?;
        let mut told = Vec::new();
        for channel in store.discord_link_channels().await? {
            let is_other = channel.mode != Mode::Off && channel.mode != mode;
            if channel.parent.is_none() && is_other {
                store.set_discord_link_mode(channel.id, mode).await?;
                told.push(channel.id);
            }
        }
        channels::tell_of(state, told);
        Ok(())
    }

    /// Which way a channel is carried: replies, in or off. False when it is not linked.
    pub async fn set_mode(
        &self,
        state: &AppState,
        channel: ChannelId,
        mode: &str,
    ) -> Result<bool, Refusal> {
        open_link(state).await?;
        let mode = self.mode_of(mode)?;
        let is_linked = state.store.set_discord_link_mode(channel, mode).await?;
        if is_linked {
            // Whoever switches it on wants it tried.
            if let Some(job) = self.job_now() {
                job.refused.forget();
            }
            channels::announce(state, channel, false).await?;
        }
        Ok(is_linked)
    }

    /// An administrator gives up a message that did not get to Discord.
    pub async fn dismiss(&self, state: &AppState, message: MessageId) -> Result<(), Refusal> {
        open_link(state).await?;
        Ok(state.store.dismiss_set_aside(message).await?)
    }

    /// An administrator looked at the many deletes and lets them go on. Those of a link that
    /// Discord ended are carried out here, where nothing else of it runs.
    pub async fn let_go(
        &self,
        state: &AppState,
        (way, choice): (Way, Held),
    ) -> Result<Status, Refusal> {
        let last = state.store.latest_discord_link().await?.ok_or(NONE)?;
        if choice == Held::Drop {
            return self.keep_what_was_deleted(state, (&last, way)).await;
        }
        if last.state == LinkState::Ended && last.held_in && way == Way::FromDiscord {
            notes::carry_out(state, false).await?;
            return self.shown(state).await;
        }
        let link = open_link(state).await?;
        let job = self.job().await;
        brake::release(state, (link.id, job.as_deref()), way.into()).await?;
        self.shown(state).await
    }

    /// The messages stay where they still are, and the link goes on without those deletes.
    async fn keep_what_was_deleted(
        &self,
        state: &AppState,
        (last, way): (&Link, Way),
    ) -> Result<Status, Refusal> {
        let is_held = match way {
            Way::FromDiscord => last.held_in,
            Way::ToDiscord => last.held_out,
        };
        if is_held {
            let from = way.into();
            state.store.forget_held_deletes(from).await?;
            brake::looked_at(state, from).await;
        }
        self.shown(state).await
    }
}
