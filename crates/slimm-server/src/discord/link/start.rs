// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! From an agreement to a running link: what has to be there, and from where each channel goes on.

use std::sync::{Arc, Mutex, RwLock};
use std::time::Instant;

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{Line, ReadError, Reader, Session, Token, Writer};
use tokio::sync::{Notify, watch};

use super::echoes::Echoes;
use super::flood::Inflow;
use super::job::{Job, Options, ROOM_KIB};
use super::world::World;
use super::{
    Links, Live, NONE, Refusal, Status, Trouble, agreement_of, answers, brake, channels, hooks,
    hosted, notes, open_link, run,
};
use crate::discord::import::hand::Hand;
use crate::discord::owner_stop::on_stop;
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState, Phase};
use crate::store::discord_link::{Link, LinkState, Side};
use crate::store::{Store, now_ms};

/// The server that was copied here, once its channels are known.
pub(super) async fn copied_guild(store: &Store) -> Result<i64, Refusal> {
    let import = store.latest_discord_import().await?;
    let removal = store.discord_removal().await?;
    if removal.is_some_and(|removal| removal.finished_at.is_none()) {
        return Err(Refusal::Conflict("the copy is being removed"));
    }
    let guild = import
        .filter(has_channels)
        .and_then(|import| import.guild_id);
    guild.ok_or(Refusal::Conflict(
        "copy the server first; a link can begin once its channels are here",
    ))
}

fn has_channels(import: &Import) -> bool {
    import.state == ImportState::Done
        || matches!(
            import.phase,
            Phase::People | Phase::History | Phase::Finishing
        )
}

/// What becomes of deletes that were held back when a link ends.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Held {
    CarryOut,
    /// The messages stay where they still are, also with a later link.
    Drop,
}

/// Why a link does not end now.
#[derive(Debug)]
pub enum StopRefusal {
    /// So many deletes are not carried out, and nobody said what is to become of them.
    Held {
        from_discord: i64,
        to_discord: i64,
    },
    Other(Refusal),
}

impl From<Refusal> for StopRefusal {
    fn from(refusal: Refusal) -> Self {
        Self::Other(refusal)
    }
}

impl From<anyhow::Error> for StopRefusal {
    fn from(err: anyhow::Error) -> Self {
        Self::Other(err.into())
    }
}

impl Links {
    /// Begins to carry, or goes on where it stopped.
    pub async fn start(&self, state: &AppState) -> Result<Status, Refusal> {
        // Read while nobody else can begin or end one.
        let mut live = self.0.live.lock().await;
        let link = open_link(state).await?;
        if link.state == LinkState::Waiting {
            return Err(Refusal::Conflict(
                "the owner of the Discord server has not agreed yet",
            ));
        }
        self.may_begin()?;
        if live.as_ref().is_some_and(|live| live.job.is_some()) {
            return Err(Refusal::Conflict("the link is running already"));
        }
        // The one that only listened makes room for the one that carries.
        *live = None;
        let result = self.run(state, &link).await;
        match result {
            Ok(new) => {
                *live = Some(new);
                // After a restart nothing is different for whoever looks.
                if link.state != LinkState::Running {
                    channels::tell_of(state, channels::listed(state).await?);
                }
            }
            Err(Trouble::There(err)) => {
                drop(live);
                if is_final(&err) && !link.is_hosted {
                    self.end(state, link.id, Some(&err.to_string())).await?;
                }
                return Err(err.into());
            }
            Err(Trouble::Here(err)) => return Err(err.into()),
            Err(Trouble::Finished) => {}
        }
        drop(live);
        self.shown(state).await
    }

    /// Chosen by the owner of the Space. A running link goes on with them at once. A `mode` is for
    /// every channel that is not left out, and for those that join later.
    pub async fn choose(
        &self,
        state: &AppState,
        (options, mode): (&Options, Option<&str>),
    ) -> Result<Status, Refusal> {
        let link = open_link(state).await?;
        if let Some(mode) = mode {
            self.set_mode_of_all(state, &link, mode).await?;
        }
        let text = serde_json::to_string(options).map_err(anyhow::Error::from)?;
        let store = &state.store;
        store.set_discord_link_options(link.id, &text).await?;
        if let Some(job) = self.job().await {
            job.set_options(options.clone());
        }
        self.shown(state).await
    }

    pub(super) async fn job(&self) -> Option<Arc<Job>> {
        let live = self.0.live.lock().await;
        live.as_ref().and_then(|live| live.job.clone())
    }

    async fn run(&self, state: &AppState, link: &Link) -> Result<Live, Trouble> {
        let store = &state.store;
        let gone = || anyhow::anyhow!("a link without its token or agreement");
        let reached = self.reach(state, link).await?;
        let (token, config) = reached.ok_or_else(gone)?;
        let agreement = agreement_of(link).ok_or_else(gone)?;
        // What was missed in a gap was not read to the end, so the session after it is no use.
        let resume = link.cursor.as_ref().filter(|_| !link.is_behind);
        let resume = resume.map(|cursor| Session {
            id: cursor.session.clone(),
            url: cursor.url.clone(),
            seq: cursor.seq as u64,
        });
        let (reader, line) =
            Reader::connect_line(Token::new(&token), config, on_stop(state), resume).await?;
        // Discord took the token a moment ago, so another refusal is not about that.
        let refused = |trouble| match trouble {
            Trouble::There(ReadError::Token) => Trouble::There(unsure()),
            other => other,
        };
        if link.is_hosted {
            let bot = reader.bot();
            store
                .name_discord_link_bot(link.id, (bot.id as i64, &bot.name))
                .await?;
        }
        let writer = reader.open_link(&agreement).await.map_err(Trouble::from);
        let job = self
            .job_of(state, link, (&*reader, writer.map_err(refused)?))
            .await;
        let job = job.map_err(refused)?;
        store
            .set_discord_link_state(link.id, LinkState::Running, None)
            .await?;
        let mut live = Live {
            id: link.id,
            reader,
            code: None,
            tasks: Vec::new(),
            job: Some(job.clone()),
        };
        live.tasks.push(self.carry(state, job, line));
        Ok(live)
    }

    async fn job_of(
        &self,
        state: &AppState,
        link: &Link,
        (reader, writer): (&Reader, Writer),
    ) -> Result<Arc<Job>, Trouble> {
        let store = &state.store;
        let source = writer.source();
        let hears_members = reader.bot().reads_members;
        let import = store.latest_discord_import().await?;
        let import = import.ok_or_else(|| anyhow::anyhow!("a link without a copy"))?;
        let options = serde_json::from_str(&import.options).unwrap_or_default();
        let hand = Hand::new(state, import.id, source.clone(), options).await?;
        let world = World::read(&*source).await?;
        store.fill_discord_link_people().await?;
        let job = Job {
            state: state.clone(),
            id: link.id,
            bot: Snowflake(reader.bot().id),
            is_hosted: link.is_hosted,
            may_write: link.may_write.into(),
            address: self.0.address.clone(),
            cdn: self.0.config.cdn.clone(),
            carries_all: link.mode.carries_all(),
            may_ping: self.0.config.may_ping,
            options: RwLock::new(serde_json::from_str(&link.options).unwrap_or_default()),
            hears_members,
            writer,
            source,
            hand,
            world: RwLock::new(world),
            hooks: hooks::Hooks::load(store, link.id).await?,
            applying: tokio::sync::Mutex::default(),
            pace: super::pace::Pace::new(self.0.config.posts_a_minute),
            echoes: Echoes::load(store).await?,
            inflow: Inflow::new(self.0.config.arrivals),
            fell_behind: Notify::new(),
            knowing: tokio::sync::Mutex::default(),
            making: tokio::sync::Mutex::default(),
            news_of_channels: Mutex::default(),
            is_ending: watch::Sender::new(link.is_ending),
            room: tokio::sync::Semaphore::new(ROOM_KIB),
            news_here: Notify::new(),
            noted: Notify::new(),
            refused: Default::default(),
            rights_moved: Notify::new(),
            channels_moved: Notify::new(),
            new_emoji: Notify::new(),
            renaming: Mutex::default(),
            since: link.agreed_at.unwrap_or(link.created_at),
            live: watch::Sender::new(false),
            fresh_at: Mutex::new(Instant::now()),
            is_hearing: false.into(),
            waiting: 0.into(),
            to_read: 0.into(),
            // Not written down yet at the first start.
            began: link.started_at.unwrap_or_else(now_ms),
            opening: tokio::sync::Mutex::default(),
            file_most: std::sync::atomic::AtomicU64::new(u64::MAX),
            loose: Mutex::default(),
            counted: Mutex::default(),
        };
        // From this moment on nothing that is said on either side is lost.
        channels::arm_all(&job).await?;
        brake::tell_again(state, link).await;
        Ok(Arc::new(job))
    }

    fn carry(&self, state: &AppState, job: Arc<Job>, line: Line) -> tokio::task::AbortHandle {
        let (links, state, id) = (self.clone(), state.clone(), job.id);
        let task = crate::blocking::detached(async move {
            let began = Instant::now();
            let trouble = match run::run(job.clone(), line).await {
                // One refused address says little; the check of the token itself tells whether it is still taken.
                Trouble::There(ReadError::Token) => match job.source.confirm().await {
                    Err(err @ (ReadError::Token | ReadError::Ended(_))) => Trouble::There(err),
                    _ => Trouble::There(unsure()),
                },
                other => other,
            };
            match &trouble {
                Trouble::Finished => return links.finished(&state, id).await,
                Trouble::There(err) if is_final(err) && !job.is_hosted => {
                    return links.ended(&state, id, err).await;
                }
                Trouble::There(err) => tracing::warn!(error = %err, "a Discord link stopped"),
                Trouble::Here(err) => tracing::error!(error = ?err, "a Discord link stopped"),
            }
            // It still counts as running, and `resume` takes it up again.
            let store = &state.store;
            let why = trouble.to_string();
            if let Err(err) = store
                .set_discord_link_state(id, LinkState::Running, Some(&why))
                .await
            {
                tracing::error!(error = %err, "a stopped Discord link could not be written down");
            }
            let rest = links.rest_after(began.elapsed());
            // Dropping what is live ends this task too, so this is the last thing it does.
            crate::blocking::detached(async move {
                links.forget(id).await;
                tokio::time::sleep(rest).await;
                super::spawn_resume(state);
            });
        });
        task.abort_handle()
    }

    /// Nothing crosses any more until it goes on. `why` is for a rest nobody here asked for.
    pub(super) async fn rest(
        &self,
        state: &AppState,
        link: &Link,
        why: Option<&str>,
    ) -> Result<(), Refusal> {
        let store = &state.store;
        store
            .set_discord_link_state(link.id, LinkState::Paused, why)
            .await?;
        if link.state == LinkState::Paused {
            return Ok(());
        }
        self.forget(link.id).await;
        // That is over in a while, and an answer lasts as long as that.
        if why != Some(hosted::AWAY) {
            answers::refuse_waiting(state).await?;
        }
        channels::tell_of(state, channels::listed(state).await?);
        if link.is_hosted {
            self.keep_looking(state);
        }
        Ok(())
    }

    /// Rests: nothing crosses, and what happens meanwhile is made up for afterwards.
    pub async fn pause(&self, state: &AppState) -> Result<Status, Refusal> {
        let link = open_link(state).await?;
        if link.state != LinkState::Running {
            return Err(Refusal::Conflict("the link is not running"));
        }
        self.rest(state, &link, None).await?;
        if link.is_hosted {
            return self.shown(state).await;
        }
        // The owner there can still end it.
        let mut live = self.0.live.lock().await;
        match self.wake(state, &link).await {
            Ok(resting) => *live = Some(resting),
            Err(Refusal::Read(why)) => {
                tracing::warn!(%why, "a paused link does not hear Discord");
            }
            Err(other) => return Err(other),
        }
        drop(live);
        self.shown(state).await
    }

    /// Ends it for good. While deletes are held back or did not get to Discord yet it needs a
    /// choice, also when Discord ended the link already. Many at once look like an accident or
    /// worse, and a few that wait would be lost without a word. Asked a second time it waits for
    /// nothing any more, except for deletes that somebody chose to have carried out.
    pub async fn stop(
        &self,
        state: &AppState,
        choice: Option<Held>,
    ) -> Result<Status, StopRefusal> {
        let store = &state.store;
        let link = store.latest_discord_link().await?.ok_or(NONE)?;
        let is_over = link.state == LinkState::Ended;
        let (from_discord, to_discord) = store.undone_discord_deletes().await?;
        let is_held = (from_discord, to_discord) != (0, 0);
        match choice {
            None if is_held => {
                return Err(StopRefusal::Held {
                    from_discord,
                    to_discord,
                });
            }
            Some(Held::Drop) => self.drop_and_end(state, &link).await?,
            _ if is_over && is_held => notes::carry_out(state, false).await?,
            _ if is_over => {}
            Some(Held::CarryOut) if is_held => self.finish(state, &link, true).await?,
            _ => self.end_or_finish(state, &link).await?,
        }
        Ok(self.shown(state).await?)
    }

    async fn drop_and_end(&self, state: &AppState, link: &Link) -> Result<(), Refusal> {
        let store = &state.store;
        store.drop_held_discord_deletes(link.is_ending).await?;
        if link.state != LinkState::Ended {
            self.end_or_finish(state, link).await?;
        }
        // What came while it still ran.
        store.drop_held_discord_deletes(link.is_ending).await?;
        for from in [Side::Discord, Side::Here] {
            brake::looked_at(state, from).await;
        }
        Ok(())
    }

    /// Ends it now, unless something of the link's own is still in a place on Discord where it
    /// must not stay. Whoever asks a second time does not want to wait for that.
    async fn end_or_finish(&self, state: &AppState, link: &Link) -> Result<(), Refusal> {
        if !link.is_ending && state.store.strays_on_discord().await? > 0 {
            return self.finish(state, link, false).await;
        }
        Ok(self.end(state, link.id, None).await?)
    }

    /// Carries out what is left and ends then. The choice is kept whatever happens now: when
    /// Discord does not answer, the link signs in for it as soon as it does.
    async fn finish(
        &self,
        state: &AppState,
        link: &Link,
        with_deletes: bool,
    ) -> Result<(), Refusal> {
        let store = &state.store;
        store.finish_discord_link(link.id, with_deletes).await?;
        if with_deletes {
            for from in [Side::Discord, Side::Here] {
                brake::looked_at(state, from).await;
            }
        }
        if let Some(job) = self.job().await {
            job.is_ending.send_replace(true);
            job.noted.notify_one();
            job.news_here.notify_one();
            return Ok(());
        }
        // A resting one has to sign in for it.
        if let Err(refusal) = self.start(state).await {
            tracing::warn!(?refusal, "a link that ends waits for Discord");
            super::spawn_resume(state.clone());
        }
        Ok(())
    }

    /// Before the copy goes: what goes here with it must stay on Discord.
    pub(in crate::discord) async fn stop_for_removal(
        &self,
        state: &AppState,
    ) -> anyhow::Result<()> {
        match state.store.latest_discord_link().await? {
            Some(link) if link.state != LinkState::Ended => {
                let why = "the copy of the server was taken out of this Space";
                self.end(state, link.id, Some(why)).await?;
            }
            _ => {}
        }
        // What was to be deleted goes with the copy.
        state.store.forget_held_discord_deletes().await?;
        brake::looked_at(state, Side::Discord).await;
        Ok(())
    }
}

fn unsure() -> ReadError {
    ReadError::Unavailable("Discord refused one request and still takes the bot".to_owned())
}

pub(super) fn is_final(err: &ReadError) -> bool {
    use slimm_discord_reader::End;
    matches!(
        err,
        ReadError::Token | ReadError::Ended(End::Stopped | End::BotRemoved | End::OwnerChanged)
    )
}
