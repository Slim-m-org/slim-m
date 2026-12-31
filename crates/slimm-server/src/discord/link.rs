// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Keeps a copied Discord server and this Space in step until everyone has moved.
//!
//! docs/discord-compat/design.md, "The link", says what crosses and why. Here is who may begin
//! and end it; [`run`] is the running link.

mod answers;
mod arrive;
mod awake;
mod brake;
mod catch_up;
mod channels;
mod compare;
mod echoes;
mod flood;
mod history;
mod hooks;
mod hosted;
mod hosted_asks;
mod inbound;
mod job;
mod letter;
mod lost;
mod marks;
mod notes;
mod outbound;
mod pace;
mod people;
mod post;
mod reacted;
mod readers;
mod resume;
mod rights;
mod run;
mod server;
mod start;
mod status;
mod stopped;
mod sweep;
mod taken;
mod text;
mod threads;
mod unsettled;
mod world;

use std::fmt;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::{Duration, Instant};

use slimm_discord_reader::{
    Agreement, Config as ReaderConfig, Offer, ReadError, Reader, Source, Token,
};
use tokio::sync::Mutex;
use tokio::task::AbortHandle;
use uuid::Uuid;

pub use super::import::Refusal;
pub(crate) use answers::NoAnswer;
pub use hosted::Said;
pub use job::Options;
pub use resume::spawn_resume;
pub use start::{Held, StopRefusal};
pub use status::{AsideStatus, ChannelStatus, Status, Way};

use super::owner_stop::on_stop;
use crate::ids::UserId;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::discord_link::{Link, LinkState, Mode, NewLink};
use job::Job;

/// How long an owner has to type the code.
const CODE_LASTS: Duration = Duration::from_secs(15 * 60);

const STILL_HELD: Refusal = Refusal::Conflict(
    "deletes of the last link are still held back; choose first what becomes of them",
);
const NONE: Refusal = Refusal::Conflict("there is no link");

/// What went wrong, by the side it went wrong on.
#[derive(Debug)]
enum Trouble {
    There(ReadError),
    Here(anyhow::Error),
    /// None at all: everything is carried out, and the link can end.
    Finished,
}

impl From<ReadError> for Trouble {
    fn from(err: ReadError) -> Self {
        Self::There(err)
    }
}

impl From<anyhow::Error> for Trouble {
    fn from(err: anyhow::Error) -> Self {
        Self::Here(err)
    }
}

impl fmt::Display for Trouble {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::There(err) => err.fmt(f),
            Self::Here(_) => f.write_str("this server had a problem; its log says more"),
            Self::Finished => f.write_str("everything is carried out"),
        }
    }
}

/// The one link this Space may have, and how to reach Discord.
#[derive(Clone)]
pub struct Links(Arc<Inner>);

struct Inner {
    config: ReaderConfig,
    /// This server's own address, where whoever runs it has set one.
    address: Option<String>,
    live: Mutex<Option<Live>>,
    /// Nothing begins any more: another process takes over.
    is_halted: AtomicBool,
    /// How often in a row the link stopped by itself soon after it began.
    quick_stops: AtomicU32,
    /// Whoever hosts this Space, if somebody does.
    host: Option<hosted::Host>,
    /// Kept beside the link, so that a pause gives nobody a new one.
    shares: pace::Shares,
}

struct Live {
    id: Uuid,
    /// Keeps the bot signed in, which is how `/move stop` is heard.
    reader: Arc<Reader>,
    code: Option<(String, Instant)>,
    /// Everything that runs for this link; dropping it stops it all.
    tasks: Vec<AbortHandle>,
    job: Option<Arc<Job>>,
}

impl Drop for Live {
    fn drop(&mut self) {
        for task in &self.tasks {
            task.abort();
        }
    }
}

impl Links {
    /// Reaches Discord the way the copy does.
    pub fn beside(imports: &super::import::Imports) -> Self {
        Self::with_host(imports, None)
    }

    fn with_host(imports: &super::import::Imports, host: Option<hosted::Host>) -> Self {
        let (config, address) = imports.reach();
        Self(Arc::new(Inner {
            config,
            address,
            live: Mutex::new(None),
            is_halted: AtomicBool::new(false),
            quick_stops: AtomicU32::new(0),
            host,
            shares: Default::default(),
        }))
    }

    fn config(&self, only: Option<i64>) -> ReaderConfig {
        ReaderConfig {
            only_guild: only.map(|id| id as u64).or(self.0.config.only_guild),
            ..self.0.config.clone()
        }
    }

    async fn connect(
        &self,
        state: &AppState,
        token: &str,
        only: Option<i64>,
    ) -> Result<Arc<Reader>, ReadError> {
        Reader::connect_with(Token::new(token), self.config(only), on_stop(state)).await
    }

    /// Takes the bot in and shows the code the server's owner has to type.
    pub async fn begin(
        &self,
        state: &AppState,
        by: UserId,
        token: &str,
        space: &str,
    ) -> Result<Status, Refusal> {
        let mut live = self.0.live.lock().await;
        let last = state.store.latest_discord_link().await?;
        if last.is_some_and(|link| link.state != LinkState::Ended) {
            return Err(Refusal::Conflict("there is a link already"));
        }
        // This one would carry them out as if somebody had let them go.
        if state.store.held_discord_deletes().await? != (0, 0) {
            return Err(STILL_HELD);
        }
        let copied = start::copied_guild(&state.store).await?;
        let reader = self.connect(state, token, Some(copied)).await?;
        let bot = reader.bot();
        if !bot.reads_content {
            return Err(Refusal::Discord(
                "turn on Message Content Intent for the bot in Discord's developer portal, or every message would be empty"
                    .to_owned(),
            ));
        }
        let new = NewLink {
            by,
            token,
            bot: (bot.id as i64, &bot.name),
            space,
            only_guild: Some(copied),
            mode: match self.0.config.carries_all {
                true => Mode::Both,
                false => Mode::Replies,
            },
            is_hosted: false,
        };
        let made = state.store.create_discord_link(&new).await?;
        let id = made.ok_or(Refusal::Conflict("there is a link already"))?;
        let mut new = Live {
            id,
            reader,
            code: None,
            tasks: Vec::new(),
            job: None,
        };
        self.offer(state, &mut new, space);
        *live = Some(new);
        drop(live);
        self.shown(state).await
    }

    fn offer(&self, state: &AppState, live: &mut Live, space: &str) {
        let code = super::import::code::new_code();
        let answer = live.reader.offer_link(Offer {
            code: code.clone(),
            space: space.to_owned(),
            is_settled: self.0.address.as_deref() == Some(space),
            valid_for: CODE_LASTS,
        });
        live.code = Some((code, Instant::now() + CODE_LASTS));
        let (links, state, id) = (self.clone(), state.clone(), live.id);
        let waiting = crate::blocking::detached(async move {
            if let Ok(agreement) = answer.await
                && let Err(err) = links.agreed(&state, id, agreement).await
            {
                tracing::error!(error = %err, "an agreement to a Discord link could not be written down");
            }
        });
        // The code before this one, if any, stops working with its task.
        for old in live.tasks.drain(..) {
            old.abort();
        }
        live.tasks.push(waiting.abort_handle());
    }

    /// Another code, when the last one ran out or was seen by somebody else.
    pub async fn renew_code(&self, state: &AppState) -> Result<Status, Refusal> {
        let link = open_link(state).await?;
        if link.state != LinkState::Waiting {
            return Err(Refusal::Conflict("the owner has agreed already"));
        }
        let mut live = self.0.live.lock().await;
        if live.as_ref().is_none_or(|live| live.id != link.id) {
            *live = Some(self.wake(state, &link).await?);
        }
        if let Some(live) = live.as_mut() {
            self.offer(state, live, &link.space);
        }
        drop(live);
        self.shown(state).await
    }

    /// The server's owner pressed the button.
    async fn agreed(&self, state: &AppState, id: Uuid, agreement: Agreement) -> anyhow::Result<()> {
        let mut live = self.0.live.lock().await;
        let Some(live) = live.as_mut().filter(|live| live.id == id) else {
            return Ok(());
        };
        live.code = None;
        let source = live.reader.open(&agreement).await?;
        let guild = source.guild().await?;
        let name = guild["name"].as_str().unwrap_or("");
        let owned = (agreement.owner as i64, agreement.agreed_at_ms);
        let store = &state.store;
        if store
            .agree_discord_link(id, (agreement.guild as i64, name), owned)
            .await?
        {
            self.listen(state, live, source);
            // Whoever runs the Space pressed the button already; only a test begins by hand.
            if !self.0.config.carries_all {
                self.begin_soon(state);
            }
        }
        Ok(())
    }

    fn begin_soon(&self, state: &AppState) {
        let (links, state) = (self.clone(), state.clone());
        crate::blocking::detached(async move {
            match links.start(&state).await {
                Ok(_) | Err(Refusal::Conflict(_)) => {}
                Err(refusal) => {
                    tracing::warn!(?refusal, "a sync did not begin by itself");
                    spawn_resume(state);
                }
            }
        });
    }

    /// Ends the link the moment the agreement ends, also while it rests.
    fn listen(&self, state: &AppState, live: &mut Live, source: Arc<dyn Source>) {
        let (links, state, id) = (self.clone(), state.clone(), live.id);
        let task = crate::blocking::detached(async move {
            let end = source.end().await;
            links.ended(&state, id, &ReadError::Ended(end)).await;
        });
        live.tasks.push(task.abort_handle());
    }

    /// Signs a bot in whose link rests, or waits for its owner.
    async fn wake(&self, state: &AppState, link: &Link) -> Result<Live, Refusal> {
        let token = state.store.discord_link_token(link.id).await?;
        let token = token.filter(|_| !link.is_hosted).ok_or(NONE)?;
        let reader = self.connect(state, &token, link.only_guild).await?;
        let mut live = Live {
            id: link.id,
            reader,
            code: None,
            tasks: Vec::new(),
            job: None,
        };
        if let Some(agreement) = agreement_of(link) {
            let source = live.reader.open(&agreement).await?;
            self.listen(state, &mut live, source);
        }
        Ok(live)
    }

    /// Whoever runs the Space ended it, and what they waited for is done.
    async fn finished(&self, state: &AppState, id: Uuid) {
        if let Err(err) = self.end(state, id, None).await {
            tracing::error!(error = %err, "an ended Discord link could not be written down");
        }
    }

    /// Discord or the server's owner ended it; that is final.
    async fn ended(&self, state: &AppState, id: Uuid, why: &ReadError) {
        if let Err(err) = self.end(state, id, Some(&why.to_string())).await {
            tracing::error!(error = %err, "an ended Discord link could not be written down");
        }
    }

    async fn end(&self, state: &AppState, id: Uuid, why: Option<&str>) -> anyhow::Result<()> {
        self.end_as(state, id, (why, true)).await
    }

    /// Written down first: a crash after that leaves nothing that still runs. `is_ours` is false
    /// when the host said it, who does not have to hear it back.
    async fn end_as(
        &self,
        state: &AppState,
        id: Uuid,
        (why, is_ours): (Option<&str>, bool),
    ) -> anyhow::Result<()> {
        let link = state.store.latest_discord_link().await?;
        let is_held = link.as_ref().is_some_and(|link| link.held_in);
        let hosted = link.filter(|link| link.is_hosted && link.id == id);
        // What was held back waits for a choice, and nobody objected to the rest.
        notes::carry_out(state, is_held).await?;
        brake::tell_what_stays_there(state).await?;
        answers::refuse_waiting(state).await?;
        let synced = channels::listed(state).await?;
        state.store.end_discord_link(id, why).await?;
        let owed = hosted.filter(|_| is_ours);
        if let Some(link) = &owed {
            state.store.owes_host_the_end(link.id, true).await?;
        }
        channels::tell_of(state, synced);
        let (links, state) = (self.clone(), state.clone());
        // Apart from this task, which may be one of those that end here.
        work::spawn("discord_link_end", async move {
            links.forget(id).await;
            if let Err(err) = links.remove_hooks(&state).await {
                tracing::warn!(error = %err, "webhooks of an ended link are still there");
            }
            if let Some(link) = owed
                && !links.tell_the_end(&state, &link).await
            {
                spawn_resume(state);
            }
        });
        Ok(())
    }

    async fn remove_hooks(&self, state: &AppState) -> anyhow::Result<()> {
        let own = (None, self.config(None));
        let gate = self.at_the_gate(self.config(None));
        let gate = gate.map(|(key, config)| (Some(key), config));
        hooks::remove_all(&state.store, (own, gate)).await
    }

    /// Stops at once and writes nothing down, as a process that dies does.
    pub async fn halt(&self) {
        let mut live = self.0.live.lock().await;
        self.0.is_halted.store(true, Ordering::Relaxed);
        *live = None;
    }

    /// Asked while `live` is held, so that nothing begins behind [`Links::halt`].
    fn may_begin(&self) -> Result<(), Refusal> {
        match self.0.is_halted.load(Ordering::Relaxed) {
            true => Err(Refusal::Conflict("this server is going down")),
            false => Ok(()),
        }
    }

    async fn forget(&self, id: Uuid) {
        let mut live = self.0.live.lock().await;
        if live.as_ref().is_some_and(|live| live.id == id) {
            *live = None;
        }
    }
}

async fn open_link(state: &AppState) -> Result<Link, Refusal> {
    let link = state.store.latest_discord_link().await?;
    link.filter(|link| link.state != LinkState::Ended)
        .ok_or(NONE)
}

fn agreement_of(link: &Link) -> Option<Agreement> {
    Some(Agreement {
        guild: link.guild_id? as u64,
        owner: link.owner_id? as u64,
        space: link.space.clone(),
        agreed_at_ms: link.agreed_at?,
        name: link.guild_name.clone(),
    })
}
