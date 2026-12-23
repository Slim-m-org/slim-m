// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copies a Discord server into this Space, after that server's owner agreed.
//!
//! The reading side is the `slimm-discord-reader` crate; this side only sees its
//! `Source`. docs/discord-compat/mapping.md says what becomes of every field.

mod book;
mod check;
mod closed;
mod erase;
mod family;
mod files;
mod gone;
mod job;
mod layout;
mod map;
mod pace;
mod people;
mod posts;
mod privates;
mod removal;
mod report;
mod resume;
mod rights;
mod run;
mod status;
mod structure;
mod walk;
mod words;

use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

use argon2::password_hash::rand_core::{OsRng, RngCore};
use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{
    Agreement, Config as ReaderConfig, Offer, ReadError, Reader, Source, Token,
};
use tokio::sync::{Mutex, Notify};
use tokio::task::AbortHandle;
use uuid::Uuid;

pub use crate::store::discord_import::{Gone, Removal, Removed};
pub(crate) use erase::announce_claim;
pub use erase::{claimed, erase, sweep};
pub use job::{Check, Options};
pub use report::{Difference, Progress, Report};
pub use resume::spawn_resume;
pub use slimm_discord_reader::Config as SourceConfig;
pub use status::{Choice, Refusal, Status};

use crate::config::Config;
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState};
use job::{Job, Stop};

/// How long an owner has to type the code.
const CODE_LASTS: Duration = Duration::from_secs(15 * 60);

const RUNNING: Refusal = Refusal::Conflict("the copy is running already");

/// The one copy that may be going on, and how to reach Discord.
#[derive(Clone)]
pub struct Imports(Arc<Inner>);

struct Inner {
    config: ReaderConfig,
    /// This server's own address, where whoever runs it has set one.
    address: Option<String>,
    live: Mutex<Option<Live>>,
}

struct Live {
    id: Uuid,
    reader: Arc<Reader>,
    code: Option<(String, Instant)>,
    source: Option<Arc<dyn Source>>,
    /// Everything that runs for this copy; dropping it stops it all.
    tasks: Vec<AbortHandle>,
    work: Option<AbortHandle>,
}

impl Live {
    fn new(id: Uuid, reader: Arc<Reader>) -> Self {
        Self {
            id,
            reader,
            code: None,
            source: None,
            tasks: Vec::new(),
            work: None,
        }
    }

    fn is_working(&self) -> bool {
        self.work.as_ref().is_some_and(|work| !work.is_finished())
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        for task in self.tasks.iter().chain(&self.work) {
            task.abort();
        }
    }
}

fn new_code() -> String {
    const LETTERS: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let mut random = [0u8; 8];
    OsRng.fill_bytes(&mut random);
    let picked = random.map(|byte| LETTERS[usize::from(byte & 31)] as char);
    let (first, second) = picked.split_at(4);
    format!(
        "{}-{}",
        first.iter().collect::<String>(),
        second.iter().collect::<String>()
    )
}

/// `https://space.example` from any address under it.
fn origin_of(address: &str) -> Option<String> {
    let origin = reqwest::Url::parse(address).ok()?.origin();
    origin.is_tuple().then(|| origin.ascii_serialization())
}

impl Imports {
    pub fn new(config: &Config) -> Self {
        let mut reader = ReaderConfig::default();
        if let Some(api) = &config.discord_api_url {
            reader.api = api.trim_end_matches('/').to_owned();
        }
        if let Some(cdn) = &config.discord_cdn_url {
            reader.cdn = cdn.trim_end_matches('/').to_owned();
            reader.file_origins = vec![reader.cdn.clone()];
        }
        let address = config.discord_redirect_uri.as_deref().and_then(origin_of);
        Self::known_as(reader, address)
    }

    /// For tests: a request that should not be made reaches nobody, least of all Discord.
    pub fn nowhere() -> Self {
        let gone = "http://127.0.0.1:9".to_owned();
        Self::with(ReaderConfig {
            api: gone.clone(),
            cdn: gone.clone(),
            file_origins: vec![gone],
            ..ReaderConfig::default()
        })
    }

    pub fn with(config: ReaderConfig) -> Self {
        Self::known_as(config, None)
    }

    pub fn known_as(config: ReaderConfig, address: Option<String>) -> Self {
        Self(Arc::new(Inner {
            config,
            address,
            live: Mutex::new(None),
        }))
    }

    /// The address the owner is shown. Without one that was set, a request has to name it.
    pub fn address(&self) -> Option<&str> {
        self.0.address.as_deref()
    }

    async fn connect(&self, token: &str, only: Option<i64>) -> Result<Arc<Reader>, ReadError> {
        let only_guild = only.map(|id| id as u64).or(self.0.config.only_guild);
        Reader::connect(
            Token::new(token),
            ReaderConfig {
                only_guild,
                ..self.0.config.clone()
            },
        )
        .await
    }

    /// Takes the bot in and shows the code its server's owner has to type.
    pub async fn begin(
        &self,
        state: &AppState,
        by: UserId,
        token: &str,
        about: (&str, Option<Snowflake>),
    ) -> Result<Status, Refusal> {
        let (space, only) = about;
        let mut live = self.0.live.lock().await;
        if state
            .store
            .latest_discord_import()
            .await?
            .is_some_and(|i| !i.state.is_over())
        {
            return Err(Refusal::Conflict("another copy is not finished"));
        }
        let removal = state.store.discord_removal().await?;
        if removal.is_some_and(|removal| removal.finished_at.is_none()) {
            return Err(Refusal::Conflict("the last copy is still being removed"));
        }
        let only = only.map(|id| id.0 as i64);
        let reader = self.connect(token, only).await?;
        if !reader.bot().reads_content {
            return Err(Refusal::Discord(
                "turn on Message Content Intent for the bot in Discord's developer portal, or every message would be empty"
                    .to_owned(),
            ));
        }
        let about = (reader.bot().name.as_str(), space, only);
        let made = state.store.create_discord_import(by, token, about).await?;
        let id = made.ok_or(Refusal::Conflict("another copy is not finished"))?;
        let mut new = Live::new(id, reader);
        self.offer(state, &mut new, space);
        *live = Some(new);
        drop(live);
        self.shown(state).await
    }

    fn offer(&self, state: &AppState, live: &mut Live, space: &str) {
        let code = new_code();
        let answer = live.reader.offer(Offer {
            code: code.clone(),
            space: space.to_owned(),
            is_settled: self.address() == Some(space),
            valid_for: CODE_LASTS,
        });
        live.code = Some((code, Instant::now() + CODE_LASTS));
        let (imports, state, id) = (self.clone(), state.clone(), live.id);
        let waiting = tokio::spawn(async move {
            if let Ok(agreement) = answer.await
                && let Err(err) = imports.agreed(&state, id, agreement).await
            {
                tracing::error!(error = %err, "an agreement to a Discord import could not be written down");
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
        let import = self.open_import(state).await?;
        if import.state != ImportState::Waiting {
            return Err(Refusal::Conflict("the owner has agreed already"));
        }
        let mut live = self.0.live.lock().await;
        self.wake(state, &mut live, &import).await?;
        if let Some(live) = live.as_mut() {
            self.offer(state, live, &import.space);
        }
        drop(live);
        self.shown(state).await
    }

    async fn open_import(&self, state: &AppState) -> Result<Import, Refusal> {
        let import = state.store.latest_discord_import().await?;
        import
            .filter(|i| !i.state.is_over())
            .ok_or(Refusal::Conflict("there is no copy going on"))
    }

    /// The server's owner pressed the button. Its name is the first thing read.
    async fn agreed(&self, state: &AppState, id: Uuid, agreement: Agreement) -> anyhow::Result<()> {
        let mut live = self.0.live.lock().await;
        let Some(live) = live.as_mut().filter(|live| live.id == id) else {
            return Ok(());
        };
        live.code = None;
        let source = live.reader.open(&agreement).await?;
        let name = source.guild().await?["name"]
            .as_str()
            .unwrap_or("")
            .to_owned();
        let guild = (agreement.guild as i64, name.as_str());
        let (owner, at) = (agreement.owner as i64, agreement.agreed_at_ms);
        if state
            .store
            .agree_discord_import(id, guild, owner, at)
            .await?
        {
            self.listen(state, live, source);
        }
        Ok(())
    }

    /// Ends the copy the moment the agreement ends, whether it runs or rests.
    fn listen(&self, state: &AppState, live: &mut Live, source: Arc<dyn Source>) {
        let (imports, state, id) = (self.clone(), state.clone(), live.id);
        live.source = Some(source.clone());
        let task = tokio::spawn(async move {
            let end = source.end().await;
            imports.over(&state, id, Stop::Ended(end)).await;
        });
        live.tasks.push(task.abort_handle());
    }

    /// Connects again after a restart, and asks who owns the server now.
    async fn wake(
        &self,
        state: &AppState,
        live: &mut Option<Live>,
        import: &Import,
    ) -> Result<(), Refusal> {
        if live.as_ref().is_some_and(|live| live.id == import.id) {
            return Ok(());
        }
        let token = state.store.discord_import_token(import.id).await?;
        let token = token.ok_or(Refusal::Conflict("the bot's token is gone"))?;
        let reader = self.connect(&token, import.only_guild).await?;
        let mut new = Live::new(import.id, reader);
        if let (Some(guild), Some(owner), Some(at)) =
            (import.guild_id, import.owner_id, import.agreed_at)
        {
            let agreement = Agreement {
                guild: guild as u64,
                owner: owner as u64,
                space: import.space.clone(),
                agreed_at_ms: at,
            };
            let source = new.reader.open(&agreement).await?;
            self.listen(state, &mut new, source);
        }
        *live = Some(new);
        Ok(())
    }

    /// [`Self::wake`], where an agreement that is over ends the copy for good.
    async fn woken(&self, state: &AppState, import: &Import) -> Result<(), Refusal> {
        let mut live = self.0.live.lock().await;
        let result = self.wake(state, &mut live, import).await;
        drop(live);
        if let Err(Refusal::Discord(why)) = &result
            && self.is_final(state, import, why).await?
        {
            return Err(Refusal::Conflict("the copy has ended"));
        }
        result
    }

    async fn is_final(&self, state: &AppState, import: &Import, why: &str) -> anyhow::Result<bool> {
        use slimm_discord_reader::End;
        let finals = [
            ReadError::Token,
            ReadError::Ended(End::Stopped),
            ReadError::Ended(End::BotRemoved),
            ReadError::Ended(End::OwnerChanged),
        ];
        if !finals.iter().any(|end| end.to_string() == why) {
            return Ok(false);
        }
        state
            .store
            .end_discord_import(import.id, ImportState::Failed, Some(why), None)
            .await
    }

    /// Begins to copy, or goes on where it stopped. Options count at the first start only.
    pub async fn start(
        &self,
        state: &AppState,
        options: Option<Options>,
    ) -> Result<Status, Refusal> {
        let import = self.open_import(state).await?;
        match import.state {
            ImportState::Waiting => {
                return Err(Refusal::Conflict(
                    "the owner of the Discord server has not agreed yet",
                ));
            }
            _ if self.is_working(import.id).await => return Err(RUNNING),
            _ => {}
        }
        // Only the first start says what to copy; after that there is a place to go on from.
        if let Some(options) = options.filter(|_| import.state == ImportState::Ready) {
            let text = serde_json::to_string(&options).map_err(anyhow::Error::from)?;
            let store = &state.store;
            store.set_discord_import_options(import.id, &text).await?;
            if let Some(guild) = import.guild_id {
                let looks_again = options.check != Check::Off;
                store.reopen_discord_channels(guild, looks_again).await?;
            }
        }
        self.woken(state, &import).await?;
        self.work(state, import.id).await?;
        self.shown(state).await
    }

    async fn work(&self, state: &AppState, id: Uuid) -> Result<(), Refusal> {
        let mut live = self.0.live.lock().await;
        let live = live.as_mut().filter(|live| live.id == id);
        let live = live.ok_or(Refusal::Conflict("there is no copy going on"))?;
        // Asked again under the lock: two starts at once must not make two walks.
        if live.is_working() {
            return Err(RUNNING);
        }
        let source = live
            .source
            .clone()
            .ok_or(Refusal::Conflict("the owner has not agreed yet"))?;
        let store = &state.store;
        let import = store
            .discord_import(id)
            .await?
            .ok_or(Refusal::Conflict("there is no copy"))?;
        store
            .set_discord_import_state(id, ImportState::Running, None)
            .await?;
        store.retry_discord_files().await?;
        let key = store.discord_key().await?;
        let job = Arc::new(Job {
            state: state.clone(),
            id,
            guild: Snowflake(source.guild_id()),
            source,
            key,
            everyone: store.imported_everyone_role().await?,
            options: serde_json::from_str(&import.options).unwrap_or_default(),
            book: RwLock::new(book::Book {
                key,
                ..book::Book::default()
            }),
            writing: Mutex::new(()),
            new_files: Notify::new(),
            rights: rights::Rights::default(),
            closed: RwLock::default(),
            unlisted: RwLock::default(),
        });
        let (imports, state) = (self.clone(), state.clone());
        let work = tokio::spawn(async move {
            match run::run(job).await {
                Ok(()) => imports.forget(id).await,
                Err(stop) => imports.over(&state, id, stop).await,
            }
        });
        live.work = Some(work.abort_handle());
        Ok(())
    }

    /// Writes down why a copy stopped; only something that may pass leaves it paused.
    async fn over(&self, state: &AppState, id: Uuid, stop: Stop) {
        let written = match &stop {
            Stop::Here => {
                let why = "this server had a problem; its log says more";
                self.rest(state, id, why).await
            }
            Stop::Later(why) => self.rest(state, id, why).await,
            Stop::Ended(end) => {
                state
                    .store
                    .end_discord_import(id, ImportState::Failed, Some(&end.to_string()), None)
                    .await
            }
            Stop::Token => {
                let why = ReadError::Token.to_string();
                state
                    .store
                    .end_discord_import(id, ImportState::Failed, Some(&why), None)
                    .await
            }
        };
        if let Err(err) = written {
            tracing::error!(error = %err, "a stopped Discord import could not be written down");
        }
        if !matches!(stop, Stop::Later(_) | Stop::Here) {
            self.forget(id).await;
        }
    }

    /// Lets the work go and says that the copy is paused, in one step for whoever starts it again.
    async fn rest(&self, state: &AppState, id: Uuid, why: &str) -> anyhow::Result<bool> {
        let mut live = self.0.live.lock().await;
        if let Some(live) = live.as_mut().filter(|live| live.id == id) {
            live.work = None;
        }
        let store = &state.store;
        store
            .set_discord_import_state(id, ImportState::Paused, Some(why))
            .await
    }

    /// Stops at once and writes nothing down, as a process that dies does.
    pub async fn halt(&self) {
        *self.0.live.lock().await = None;
    }

    async fn forget(&self, id: Uuid) {
        let mut live = self.0.live.lock().await;
        if live.as_ref().is_some_and(|live| live.id == id) {
            *live = None;
        }
    }
}
