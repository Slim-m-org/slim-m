// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copies a Discord server into this Space, after that server's owner agreed, or a Slack
//! workspace from its export file.
//!
//! The reading side is the `slimm-discord-reader` crate; this side only sees its
//! `Source`. docs/discord-compat/mapping.md says what becomes of every field.

mod activity;
mod asked;
pub(crate) mod banner;
mod book;
mod check;
mod claimed_picture;
mod closed;
pub(in crate::discord) mod code;
mod connect;
mod counts;
mod emoji;
mod erase;
mod expire;
mod expressions;
mod family;
mod files;
mod files_that_fit;
mod gifs;
mod gone;
pub(in crate::discord) mod hand;
mod hosted;
mod job;
mod last_time;
mod layout;
mod links;
mod live;
mod make_way;
mod map;
mod mend;
mod names;
mod new_address;
mod pace;
mod patience;
mod people;
mod pictures;
mod post_pictures;
mod posts;
mod privates;
mod problem;
mod proof;
mod removal;
mod report;
mod resume;
mod rights;
mod run;
mod slack;
mod small;
mod speed;
mod status;
mod stopped;
mod structure;
mod tell;
mod topics;
mod walk;
mod words;

use std::sync::atomic::AtomicBool;
use std::sync::{Arc, RwLock};

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{Agreement, Config as ReaderConfig, Offer, Reader, Source};
use tokio::sync::{Mutex, Notify};
use uuid::Uuid;

pub use crate::store::discord_import::{Gone, Removal, Removed};
pub use activity::{Kind, Now, Recent};
pub use banner::copy_missing_banner;
pub(in crate::discord) use connect::invite;
pub use emoji::mend as mend_emoji;
pub(crate) use erase::{announce_claim, claim_waiting, erase_in, link_changed};
pub use erase::{claimed, erase, sweep};
pub use expire::expire;
pub(crate) use expire::{A_FILE_RESTS_MS, RESTS_AT_MOST_MS};
pub use expressions::mend as mend_expressions;
pub use hosted::{HostMove, HostedFiles, Wish};
pub use job::{Check, Options};
pub(crate) use names::Search;
pub use patience::WaitingFor;
pub use report::{Difference, Progress, Report};
pub use resume::{go_on, spawn_resume};
pub use slack::{ExportStatus, NoPart, PART_MAX, Settings as SlackSettings};
pub use slimm_discord_reader::Config as SourceConfig;
pub use slimm_slack_reader::{Origins as SlackOrigins, Summary as SlackSummary};
pub use status::{Choice, Refusal, Status};
pub(in crate::discord) use stopped::IN_TIME;

use crate::config::Config;
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::SessionContext;
use crate::store::discord_import::{Import, ImportState, NewImport, Origin};
use activity::Activity;
use code::CodePlace;
use connect::Wanted;
use job::{Job, Stop};
use live::{ENDED, Live};
use names::Names;
use patience::Patience;
use problem::{Problem, SERVER_PROBLEM};

const RUNNING: Refusal = Refusal::Conflict("the copy is running already");
const NO_BOT: Refusal = Refusal::Conflict("a copy from Slack has no bot");

/// The one copy that may be going on, and how to reach Discord.
#[derive(Clone)]
pub struct Imports(
    Arc<Inner>,
    /// The owner who asks for what is done with it, if it is not this server itself.
    Option<SessionContext>,
);

struct Inner {
    config: ReaderConfig,
    slack: SlackSettings,
    /// This server's own address, where whoever runs it has set one.
    address: Option<String>,
    /// Where the bot of whoever hosts this server is reached, if somebody does.
    gate: Option<hosted::Gate>,
    host: hosted::HostSays,
    /// Never held while Discord is asked.
    live: Mutex<Option<Live>>,
    /// Held by whoever signs the bot in.
    turn: Mutex<()>,
    /// Held while a part of an export is written.
    receiving: Mutex<()>,
    /// Told when a copy is cancelled, so that nobody goes on connecting for it.
    cancelled: Notify,
    /// Held until a copy that was stopped has written its last; taken before `live`.
    stopping: Mutex<()>,
    /// Held by whoever puts right what is copied already, so that its pictures are never fetched
    /// and made smaller beside those of others.
    mending: Arc<Mutex<()>>,
    names: Names,
    code: CodePlace,
    patience: Arc<Patience>,
    activity: Arc<Activity>,
    /// Whether something ends a copy that nobody goes on with.
    is_watched: AtomicBool,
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
            reader.media = reader.cdn.clone();
            reader.file_origins = vec![reader.cdn.clone()];
        }
        let address = config.discord_redirect_uri.as_deref().and_then(origin_of);
        Self::made(
            reader,
            (SlackSettings::of(config), address),
            hosted::Gate::new(config),
        )
    }

    /// For tests: a request that should not be made reaches nobody, least of all Discord.
    pub fn nowhere() -> Self {
        let gone = "http://127.0.0.1:9".to_owned();
        Self::with(ReaderConfig {
            api: gone.clone(),
            cdn: gone.clone(),
            media: gone.clone(),
            file_origins: vec![gone],
            ..ReaderConfig::default()
        })
    }

    pub fn with(config: ReaderConfig) -> Self {
        Self::known_as(config, None)
    }

    /// How Discord is reached and what this server calls itself, for the link.
    pub(super) fn reach(&self) -> (ReaderConfig, Option<String>) {
        (self.0.config.clone(), self.0.address.clone())
    }

    pub fn known_as(config: ReaderConfig, address: Option<String>) -> Self {
        Self::made(
            config,
            (SlackSettings::of(&Config::default()), address),
            None,
        )
    }

    /// For tests: a server that is hosted, with the address of the gate and its key there.
    pub fn hosted(config: ReaderConfig, (url, key): (String, String)) -> Self {
        let has_line = false;
        let gate = Some(hosted::Gate { url, key, has_line });
        Self::made(config, (SlackSettings::of(&Config::default()), None), gate)
    }

    /// For tests: a hosted server that also speaks to its host directly.
    pub fn hosted_with_line(config: ReaderConfig, (url, key): (String, String)) -> Self {
        let has_line = true;
        let gate = Some(hosted::Gate { url, key, has_line });
        Self::made(config, (SlackSettings::of(&Config::default()), None), gate)
    }

    /// For tests: the same with other settings for copies from Slack.
    pub fn with_slack(self, slack: SlackSettings) -> Self {
        Self::made(self.0.config.clone(), (slack, self.0.address.clone()), None)
    }

    fn made(
        config: ReaderConfig,
        (slack, address): (SlackSettings, Option<String>),
        gate: Option<hosted::Gate>,
    ) -> Self {
        let inner = Inner {
            config,
            slack,
            address,
            gate,
            host: hosted::HostSays::default(),
            live: Mutex::default(),
            turn: Mutex::default(),
            receiving: Mutex::default(),
            cancelled: Notify::new(),
            stopping: Mutex::default(),
            mending: Arc::default(),
            names: Names::default(),
            code: CodePlace::default(),
            patience: Arc::default(),
            activity: Arc::default(),
            is_watched: AtomicBool::default(),
        };
        Self(Arc::new(inner), None)
    }

    fn reader_config(&self) -> &ReaderConfig {
        &self.0.config
    }

    /// The address the owner is shown. Without one that was set, a request has to name it.
    pub fn address(&self) -> Option<&str> {
        self.0.address.as_deref()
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
        let _turn = self.0.turn.lock().await;
        self.may_begin(state).await?;
        crate::discord::settle_old_numbers(&state.store).await?;
        let only = only.map(|id| id.0 as i64);
        let connecting = self.connect(state, token, only, Wanted::new(None));
        let reader = self.in_time(connecting).await?;
        // A removal may have begun meanwhile, and takes the same lock.
        let mut live = self.0.live.lock().await;
        self.may_begin(state).await?;
        let new = NewImport {
            bot_name: &reader.bot().name,
            application: reader.bot().application as i64,
            space,
            only_guild: only,
        };
        let turn = self.turn_to_write(state).await?;
        let made = state.store.create_discord_import(turn, by, (token, new));
        let made = made.await?;
        let id = made.ok_or(Refusal::Conflict("another copy is not finished"))?;
        self.watch(state);
        let mut new = Live::new(id, Some(reader.clone()), self.0.code.clone());
        self.offer(state, &mut new, (&reader, space));
        *live = Some(new);
        drop(live);
        tell::open_apps(state);
        self.shown(state).await
    }

    async fn may_begin(&self, state: &AppState) -> Result<(), Refusal> {
        let last = state.store.latest_discord_import().await?;
        if last.is_some_and(|import| !import.state.is_over()) {
            return Err(Refusal::Conflict("another copy is not finished"));
        }
        let removal = state.store.discord_removal().await?;
        if removal.is_some_and(|removal| removal.finished_at.is_none()) {
            return Err(Refusal::Conflict("the last copy is still being removed"));
        }
        Ok(())
    }

    fn offer(&self, state: &AppState, live: &mut Live, (reader, space): (&Reader, &str)) {
        let code = code::new_code();
        let answer = reader.offer(Offer {
            code: code.clone(),
            space: space.to_owned(),
            is_settled: self.address() == Some(space),
            valid_for: code::LASTS,
        });
        live.show_code(code);
        let (imports, state, id) = (self.clone(), state.clone(), live.id);
        live.answer = Some(crate::sleep::work::spawn("discord_import", async move {
            let Ok(agreement) = answer.await else { return };
            match imports.agreed(&state, id, &agreement).await {
                // On its own, because a new code waits for this task.
                Ok(true) => {
                    crate::blocking::detached(async move {
                        if let Err(err) = imports.woken(&state).await {
                            tracing::warn!(?err, "nobody listens for the end of an agreement yet");
                        }
                    });
                }
                Ok(false) => {}
                Err(err) => {
                    tracing::error!(error = %err, "an agreement to a Discord import could not be written down");
                }
            }
        }));
    }

    /// Another code, when the last one ran out or was seen by somebody else.
    pub async fn renew_code(&self, state: &AppState) -> Result<Status, Refusal> {
        const AGREED: Refusal = Refusal::Conflict("the owner has agreed already");
        match self.open_import(state).await? {
            import if import.origin == Origin::Slack => return Err(NO_BOT),
            import if import.state != ImportState::Waiting => return Err(AGREED),
            _ => {}
        }
        let import = self.woken(state).await?;
        let reader = {
            let live = self.0.live.lock().await;
            let live = live.as_ref().filter(|live| live.id == import.id);
            live.and_then(|live| live.reader.clone()).ok_or(ENDED)?
        };
        // Nobody can answer a code that a bot with a dead token shows.
        if let Err(err) = reader.reads_content_now().await {
            let is_by = |live: &Live| live.is_of(&reader);
            return Err(self.lost(state, import.id, err, is_by).await?);
        }
        // Before the old code goes, so that a refusal changes nothing.
        let turn = self.turn_to_write(state).await?;
        if !state.store.renew_discord_code(turn, import.id).await? {
            return Err(AGREED);
        }
        // Whoever agreed until now is told so at Discord, and then it counts.
        reader.withdraw();
        let mut live = self.0.live.lock().await;
        let live_one = live.as_mut().filter(|live| live.id == import.id);
        let live_one = live_one.ok_or(ENDED)?;
        if let Some(answer) = live_one.answer.take() {
            answer.await.ok();
        }
        let now = state.store.discord_import(import.id).await?;
        if now.is_none_or(|import| import.state != ImportState::Waiting) {
            return Err(AGREED);
        }
        self.offer(state, live_one, (&reader, &import.space));
        drop(live);
        self.shown(state).await
    }

    async fn open_import(&self, state: &AppState) -> Result<Import, Refusal> {
        let import = state.store.latest_discord_import().await?;
        import
            .filter(|i| !i.state.is_over())
            .ok_or(Refusal::Conflict("there is no copy going on"))
    }

    /// Writes down that the server's owner pressed the button, before Discord is asked for anything.
    async fn agreed(
        &self,
        state: &AppState,
        id: Uuid,
        agreement: &Agreement,
    ) -> anyhow::Result<bool> {
        let store = &state.store;
        last_time::choose_again(store, id, agreement.guild as i64, true).await?;
        let guild = (agreement.guild as i64, agreement.name.as_str());
        let (owner, at) = (agreement.owner as i64, agreement.agreed_at_ms);
        let is_agreed = store
            .agree_discord_import(id, guild, Some(owner), at)
            .await?;
        self.0.code.clear(id);
        tell::open_apps(state);
        Ok(is_agreed)
    }

    /// Ends the copy the moment the agreement ends, whether it runs or rests.
    fn listen(&self, state: &AppState, live: &mut Live, source: Arc<dyn Source>) {
        let (imports, state, id) = (self.clone(), state.clone(), live.id);
        live.source = Some(source.clone());
        let task = crate::blocking::detached(async move {
            let end = source.end().await;
            imports.over(&state, id, Stop::Ended(end), &source).await;
        });
        live.listening = Some(task.abort_handle());
    }

    /// Begins to copy, or goes on where it stopped. Options count at the first start only.
    pub async fn start(
        &self,
        state: &AppState,
        options: Option<Options>,
    ) -> Result<Status, Refusal> {
        let import = self.open_import(state).await?;
        match import.state {
            ImportState::Waiting => return Err(status::not_ready(import.origin)),
            _ if self.is_working(import.id).await => return Err(RUNNING),
            _ => {}
        }
        // Only the first start says what to copy; after that there is a place to go on from.
        if import.state == ImportState::Ready {
            let mut options = match options {
                Some(options) => options,
                None => serde_json::from_str(&import.options).unwrap_or_default(),
            };
            options.hosted = self.is_hosted(state, import.id).await?;
            let text = serde_json::to_string(&options).map_err(anyhow::Error::from)?;
            let looks_again = options.check != Check::Off;
            let turn = self.turn_to_write(state).await?;
            let prepared =
                state
                    .store
                    .prepare_discord_import(turn, import.id, (&text, looks_again));
            if !prepared.await? {
                // Cancelled a moment ago, or begun by another start.
                self.open_import(state).await?;
                return Err(RUNNING);
            }
        }
        self.woken(state).await?;
        self.work(state, import.id).await?;
        self.shown(state).await
    }

    async fn work(&self, state: &AppState, id: Uuid) -> Result<(), Refusal> {
        let _stopping = self.0.stopping.lock().await;
        let mut live = self.0.live.lock().await;
        let found = live.as_mut().filter(|live| live.id == id).ok_or(ENDED)?;
        // Asked again under the lock: two starts at once must not make two walks.
        if found.is_working() {
            return Err(RUNNING);
        }
        let source = found
            .source
            .clone()
            .ok_or(Refusal::Conflict("the owner has not agreed yet"))?;
        let store = &state.store;
        let key = store.discord_key().await?;
        let everyone = store.imported_everyone_role().await?;
        let turn = self.turn_to_write(state).await?;
        let Some(options) = store.run_discord_import(turn, id).await? else {
            // Cancelled a moment ago, it must not run again.
            *live = None;
            return Err(ENDED);
        };
        let import = store.discord_import(id).await?.ok_or(ENDED)?;
        let job = Arc::new(Job {
            state: state.clone(),
            id,
            origin: import.origin,
            guild: Snowflake(source.guild_id()),
            source,
            key,
            everyone,
            options: serde_json::from_str(&options).unwrap_or_default(),
            book: RwLock::new(book::Book {
                key,
                origin: import.origin,
                stores: book::stores_of(import.origin, &self.0.config),
                ..book::Book::default()
            }),
            writing: Mutex::new(()),
            new_files: Notify::new(),
            is_sync: false,
            rights: rights::Rights::default(),
            closed: RwLock::default(),
            unlisted: RwLock::default(),
            patience: self.0.patience.clone(),
            activity: self.0.activity.clone(),
        });
        self.0.activity.begin(id);
        tell::open_apps(state);
        found.counts = None;
        let (imports, state) = (self.clone(), state.clone());
        let source = job.source.clone();
        let with_pictures = job.options.avatars && job.origin == Origin::Discord;
        found.work = Some(crate::sleep::work::spawn("discord_import", async move {
            match run::run(job).await {
                Ok(()) => {
                    if let Err(err) = mend::after_a_copy(&state, with_pictures).await {
                        tracing::warn!(error = %err, "copied people could not be put right yet");
                    }
                    tell::owner(&state, id);
                    // Forgetting a copy ends its work, which is this task.
                    crate::blocking::detached(async move {
                        drop(imports.forget(id).await);
                        slack::tidy(&state).await;
                    });
                }
                Err(stop) => imports.over(&state, id, stop, &source).await,
            }
        }));
        Ok(())
    }

    /// Writes down why a copy stopped; only something that may pass leaves it paused.
    async fn over(&self, state: &AppState, id: Uuid, stop: Stop, by: &Arc<dyn Source>) {
        let written = match stop {
            Stop::Here => {
                let why = "this server had a problem; its log says more";
                self.rest(state, id, &Problem::new(SERVER_PROBLEM, why))
                    .await
            }
            Stop::Later(why) => self.rest(state, id, &why).await,
            Stop::Ended(end) => {
                let why = Problem::from(end);
                let end = (ImportState::Failed, Some(why));
                let ended = self.finish(state, id, end).await;
                ended.map_err(|refusal| anyhow::anyhow!("{refusal:?}"))
            }
            Stop::Token => {
                let is_by = |live: &Live| live.source.as_ref().is_some_and(|s| Arc::ptr_eq(s, by));
                self.ask_for_token(state, id, is_by).await
            }
        };
        if let Err(err) = written {
            tracing::error!(error = %err, "a stopped Discord import could not be written down");
        }
    }
}
