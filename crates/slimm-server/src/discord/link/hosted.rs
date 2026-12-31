// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sync with the bot of whoever hosts this Space. The bot's token stays with the host: its gate
//! passes on what happens on that one server, and only a word of the host ends the sync, never a
//! request that was refused.

use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as BASE64;
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord_reader::{Agreement, Config as ReaderConfig, Gate, ReadError};

use super::hosted_asks::Asked;
use super::job::Job;
use super::{Links, Refusal, Trouble, agreement_of, start};
use crate::arrange::Arrange as _;
use crate::config::Config;
use crate::data_key::DataKey;
use crate::discord::import::Imports;
use crate::host_line::HostLine;
use crate::sleep::work;
use crate::state::AppState;
use crate::store::discord_link::{Link, LinkState, Mode, NewLink};

/// The key the gate knows a Space by when it keeps it in step; the copy has one of its own.
const KEY_INFO: &[u8] = b"slimm host line v1: sync";
/// What stands in the database where another sync has its token.
pub(super) const MARK: &str = "host";
/// While the sync rests or waits for its owner, the host is asked this often.
const LOOK_EVERY: Duration = Duration::from_secs(60);
/// The gate answers every heartbeat, one each ten seconds.
const SILENT_AFTER: Duration = Duration::from_secs(45);
/// The gate knows within this time what the host agreed to.
const GATE_LEARNS_WITHIN: Duration = Duration::from_secs(5 * 60);
const TELL_EVERY: Duration = Duration::from_secs(5);
/// More than that the gate does not take.
const MOST_PEOPLE: usize = 25_000;

/// The one rest that is nobody's wish.
pub(super) const AWAY: &str = "Discord does not answer";

const NOBODY: Refusal = Refusal::Conflict("nobody has an account in this Space yet");
const OWN_BOT: Refusal = Refusal::Conflict("this Space already syncs through its own bot");

/// Whoever hosts this Space, as the sync knows them.
pub(super) struct Host {
    url: String,
    key: String,
    pub line: HostLine,
    pub asked: Mutex<Option<Asked>>,
    /// What the host says is taken in one after the other.
    word: tokio::sync::Mutex<()>,
    is_looking: AtomicBool,
    /// When somebody here let the sync go on.
    pub goes_on: Mutex<Option<Instant>>,
}

impl Host {
    fn new(config: &Config, key: &DataKey) -> anyhow::Result<Option<Self>> {
        let Some(line) = HostLine::new(config, key)? else {
            return Ok(None);
        };
        let (Some(url), Some(known)) = (&config.move_gate_url, &config.move_gate_key) else {
            return Ok(None);
        };
        let mut parts = known.splitn(3, '.');
        let (Some("mv1"), Some(space), Some(_)) = (parts.next(), parts.next(), parts.next()) else {
            return Ok(None);
        };
        Ok(Some(Self {
            url: url.trim_end_matches('/').to_owned(),
            key: format!("sy1.{space}.{}", BASE64.encode(key.subkey(KEY_INFO))),
            line,
            asked: Mutex::default(),
            word: tokio::sync::Mutex::default(),
            is_looking: AtomicBool::new(false),
            goes_on: Mutex::default(),
        }))
    }
}

impl Host {
    /// Whether a rest that somebody here wanted is over, though the gate may not know it yet.
    fn just_went_on(&self) -> bool {
        let at = *self.goes_on.lock().expect("nothing panics under this lock");
        at.is_some_and(|at| at.elapsed() < GATE_LEARNS_WITHIN)
    }
}

/// How the sync stands, in the words of the host.
#[derive(Debug, Clone, Deserialize)]
pub struct Said {
    state: Standing,
    guild_id: Option<String>,
    guild_name: Option<String>,
    owner_id: Option<String>,
    agreed_at: Option<i64>,
    may_write: Option<bool>,
    why: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Standing {
    On,
    Held,
    Ended,
    None,
    /// A word of a host that is newer than this server.
    #[serde(other)]
    Unknown,
}

impl Said {
    /// What the owner of the Discord server agreed to.
    fn agreement(&self, space: &str) -> Option<Agreement> {
        let number = |text: &Option<String>| text.as_deref()?.parse().ok();
        Some(Agreement {
            guild: number(&self.guild_id)?,
            owner: number(&self.owner_id)?,
            space: space.to_owned(),
            agreed_at_ms: self.agreed_at?,
            name: self.guild_name.clone().unwrap_or_default(),
        })
    }
}

/// Why the sync rests, for people. `None` when somebody here paused it.
fn why_held(word: Option<&str>) -> Option<&'static str> {
    Some(match word {
        Some("paused") => return None,
        Some("payment") => "the sync rests until this Space is paid for",
        Some("closing") => "the sync rests because this Space is closing",
        Some("moving") => "the sync rests while this Space moves",
        Some("bot_gone") => "the bot is not on the Discord server any more",
        Some("no_rights") => "the bot has too few rights on the Discord server",
        Some("discord_away") => AWAY,
        _ => "the sync rests; whoever hosts this Space can say why",
    })
}

fn why_ended(word: Option<&str>) -> Option<&'static str> {
    Some(match word {
        None | Some("stopped") => return None,
        Some("owner_there") => "the owner of the Discord server stopped the sync",
        Some("owner_changed") => "the Discord server has a new owner, who has not agreed",
        Some("bot_gone") => "the bot was removed from the Discord server",
        Some("too_long") => "the sync rested for too long",
        Some("moved_out" | "handed_over") => "this Space moved to another host",
        _ => "whoever hosts this Space ended the sync",
    })
}

impl Links {
    /// Reaches Discord the way the copy does, or through the gate of whoever hosts this Space.
    pub fn of(imports: &Imports, config: &Config, key: &DataKey) -> anyhow::Result<Self> {
        Ok(Self::with_host(imports, Host::new(config, key)?))
    }

    pub(super) fn host(&self) -> Option<&Host> {
        self.0.host.as_ref()
    }

    /// Whether the bot of the host keeps this Space in step, or would.
    pub async fn is_hosted(&self, state: &AppState) -> anyhow::Result<bool> {
        let link = state.store.latest_discord_link().await?;
        let open = link.filter(|link| link.state != LinkState::Ended);
        Ok(open.map_or(self.host().is_some(), |link| link.is_hosted))
    }

    /// How a link reaches Discord: the token and the address it is good for.
    pub(super) async fn reach(
        &self,
        state: &AppState,
        link: &Link,
    ) -> anyhow::Result<Option<(String, ReaderConfig)>> {
        let config = self.config(link.only_guild);
        if !link.is_hosted {
            let token = state.store.discord_link_token(link.id).await?;
            return Ok(token.map(|token| (token, config)));
        }
        Ok(self.at_the_gate(config))
    }

    pub(super) fn at_the_gate(&self, config: ReaderConfig) -> Option<(String, ReaderConfig)> {
        let host = self.host()?;
        let config = ReaderConfig {
            api: host.url.clone(),
            is_gate: true,
            silent_after: SILENT_AFTER,
            ..config
        };
        Some((host.key.clone(), config))
    }

    fn gate(&self) -> Result<Gate, Refusal> {
        let reached = self.at_the_gate(self.config(None));
        let (key, config) = reached.ok_or(Refusal::Conflict("nobody hosts this Space"))?;
        Ok(Gate::new(&key, &config)?)
    }

    /// A word of the host that this server did not ask for. While the gate does not answer, that is
    /// tried again beside this.
    pub async fn host_told(&self, state: &AppState, said: &Said) -> Result<bool, Refusal> {
        match self.host_says(state, said).await {
            Err(Refusal::Read(why)) => {
                tracing::warn!(%why, "the sync waits for the gate");
                super::spawn_resume(state.clone());
                Ok(false)
            }
            other => other,
        }
    }

    /// The host says how things stand, and this Space follows. Returns whether everything that was
    /// missed is read.
    async fn host_says(&self, state: &AppState, said: &Said) -> Result<bool, Refusal> {
        let host = self
            .host()
            .ok_or(Refusal::Conflict("nobody hosts this Space"))?;
        let _word = host.word.lock().await;
        let last = state.store.latest_discord_link().await?;
        let open = last
            .as_ref()
            .filter(|link| link.state != LinkState::Ended)
            .cloned();
        if open.as_ref().is_some_and(|link| !link.is_hosted) {
            return match said.state {
                Standing::On => Err(OWN_BOT),
                _ => Ok(false),
            };
        }
        // One that waits for its owner is none yet in the eyes of the host.
        let agreed = open.clone().filter(|link| link.state != LinkState::Waiting);
        match said.state {
            Standing::On => self.host_begins(state, (last, open), said).await?,
            // The host took it, and the gate hears of that a moment later.
            Standing::Held if said.why.as_deref() == Some("paused") && host.just_went_on() => {}
            Standing::Held => {
                if let Some(link) = agreed {
                    self.rest(state, &link, why_held(said.why.as_deref()))
                        .await?;
                }
            }
            Standing::Ended | Standing::None => {
                if let Some(link) = agreed {
                    let why = why_ended(said.why.as_deref());
                    self.end_as(state, link.id, (why, false)).await?;
                }
            }
            Standing::Unknown => tracing::warn!("the host says something new about the sync"),
        }
        Ok(self.job().await.is_some_and(|job| *job.live.borrow()))
    }

    async fn host_begins(
        &self,
        state: &AppState,
        (last, open): (Option<Link>, Option<Link>),
        said: &Said,
    ) -> Result<(), Refusal> {
        let store = &state.store;
        let owner = crate::http::space_owner::settled_owner(state)
            .await?
            .ok_or(NOBODY)?;
        let copied = start::copied_guild(store).await?;
        let space = self.0.address.clone().unwrap_or_default();
        let agreement = said.agreement(&space);
        let agreement = agreement.ok_or(Refusal::Conflict("nobody is named who agreed"))?;
        if agreement.guild as i64 != copied {
            return Err(Refusal::Conflict("another server was copied"));
        }
        let is_same = |link: &Link| {
            agreement_of(link).is_some_and(|known| {
                (known.guild, known.owner, known.agreed_at_ms)
                    == (agreement.guild, agreement.owner, agreement.agreed_at_ms)
            })
        };
        let may_write = said.may_write.unwrap_or(true);
        let id = match (open, last) {
            (Some(link), _) if link.state == LinkState::Waiting => link.id,
            (Some(link), _) if is_same(&link) => {
                store.set_discord_link_may_write(link.id, may_write).await?;
                return self.host_goes_on(state, &link).await;
            }
            // The host did not hear yet that it ended here.
            (None, Some(link)) if link.is_hosted && is_same(&link) => {
                store.owes_host_the_end(link.id, true).await?;
                self.tell_the_end(state, &link).await;
                return Ok(());
            }
            (old, _) => {
                if let Some(old) = old {
                    let why = "the owner of the Discord server agreed to a new one";
                    self.end_as(state, old.id, (Some(why), false)).await?;
                }
                let new = NewLink {
                    by: owner,
                    token: MARK,
                    bot: (0, ""),
                    space: &space,
                    only_guild: Some(copied),
                    mode: Mode::Replies,
                    is_hosted: true,
                };
                let made = store.create_discord_link(&new).await?;
                made.ok_or(Refusal::Conflict("there is a link already"))?
            }
        };
        store.set_discord_link_may_write(id, may_write).await?;
        let owned = (agreement.owner as i64, agreement.agreed_at_ms);
        store
            .agree_discord_link(id, (copied, &agreement.name), owned)
            .await?;
        self.go_on_now(state).await
    }

    /// Both sides know this sync, and the host wants it to run.
    async fn host_goes_on(&self, state: &AppState, link: &Link) -> Result<(), Refusal> {
        // Paused here, and the host did not hear of it: whoever pressed that meant it.
        if link.state == LinkState::Paused && link.problem.is_none() {
            self.tell_host(state, link, "pause").await;
            return Ok(());
        }
        match self.job().await {
            Some(job) => {
                let link = state.store.latest_discord_link().await?;
                job.may_write
                    .store(link.is_some_and(|link| link.may_write), Ordering::Relaxed);
                job.refused.forget();
                job.moved();
                Ok(())
            }
            None => self.go_on_now(state).await,
        }
    }

    async fn go_on_now(&self, state: &AppState) -> Result<(), Refusal> {
        match self.start(state).await {
            Err(Refusal::Read(why)) => {
                let store = &state.store;
                if let Some(link) = store.latest_discord_link().await? {
                    let problem = why.to_string();
                    store
                        .set_discord_link_state(link.id, LinkState::Running, Some(&problem))
                        .await?;
                }
                Err(Refusal::Read(why))
            }
            other => other.map(drop),
        }
    }

    /// After a start of this server, and as often as that did not work.
    pub(super) async fn go_on_hosted(&self, state: &AppState, link: &Link) -> Result<(), Refusal> {
        if self.host().is_none() {
            let why = why_ended(Some("moved_out"));
            return Ok(self.end_as(state, link.id, (why, false)).await?);
        }
        self.keep_looking(state);
        match self.look(state).await {
            // The host did not speak yet, or the gate starts anew: what was agreed still holds.
            Err(Refusal::Read(why)) if link.state != LinkState::Running => {
                tracing::debug!(%why, "a resting sync looks again later");
                Ok(())
            }
            Err(Refusal::Read(_)) => self.go_on_now(state).await,
            other => other.map(drop),
        }
    }

    /// Asks the host how the sync stands and follows that.
    pub(super) async fn look(&self, state: &AppState) -> Result<bool, Refusal> {
        let said = self.gate()?.sync().await?;
        let said: Said = serde_json::from_value(said)
            .map_err(|_| ReadError::Unavailable("the host said nothing to read".to_owned()))?;
        self.host_says(state, &said).await
    }

    /// Looks every minute as long as a sync of the host does not run here.
    pub(super) fn keep_looking(&self, state: &AppState) {
        let Some(host) = self.host() else { return };
        if host.is_looking.swap(true, Ordering::Relaxed) {
            return;
        }
        let (links, state) = (self.clone(), state.clone());
        crate::blocking::detached(async move {
            loop {
                tokio::time::sleep(LOOK_EVERY).await;
                let link = state.store.latest_discord_link().await;
                let rests = [LinkState::Waiting, LinkState::Ready, LinkState::Paused];
                let is_resting = |link: Link| link.is_hosted && rests.contains(&link.state);
                if !link.ok().flatten().is_some_and(is_resting) {
                    break;
                }
                if let Err(refusal) = links.look(&state).await {
                    tracing::debug!(?refusal, "the host did not say how the sync stands");
                }
            }
            if let Some(host) = links.host() {
                host.is_looking.store(false, Ordering::Relaxed);
            }
        });
    }
}

/// The host said something over the open line, or shut it.
pub(super) fn heard(job: &Job, said: Option<&Value>) {
    let said = said.map(|said| serde_json::from_value::<Said>(said.clone()));
    let state = job.state.clone();
    // Apart from the job, which may end by it.
    work::spawn("discord_link_word", async move {
        let links = state.discord_links.clone();
        let followed = match said {
            Some(Ok(said)) => links.host_told(&state, &said).await,
            _ => links.look(&state).await,
        };
        if let Err(refusal) = followed {
            tracing::warn!(
                ?refusal,
                "a word of the host about the sync was not followed"
            );
        }
    });
}

/// Keeps the gate knowing whose pings are worth waking this Space for.
pub(super) async fn tell_people(job: &Job) -> Result<(), Trouble> {
    let links = &job.state.discord_links;
    if !job.is_hosted {
        return std::future::pending().await;
    }
    let Ok(gate) = links.gate() else {
        return Err(anyhow::anyhow!("a sync of the host without a host").into());
    };
    let mut told: Option<(Instant, Vec<u64>)> = None;
    loop {
        job.until_live().await;
        let people = job.state.store.discord_members().await?.into_iter();
        let mut people: Vec<u64> = people.map(|(_, number, _)| number.0).collect();
        people.arrange();
        people.truncate(MOST_PEOPLE);
        // With a new session the gate may be another one that knows nobody.
        let since = *job.fresh_at.lock().expect("nothing panics under this lock");
        if !told
            .as_ref()
            .is_some_and(|(at, known)| *at > since && *known == people)
        {
            let now = Instant::now();
            match gate.tell_people(&people).await {
                Ok(()) => told = Some((now, people)),
                Err(err) => {
                    tracing::warn!(error = %err, "the host does not know our people yet");
                    tokio::time::sleep(LOOK_EVERY).await;
                }
            }
        }
        tokio::time::sleep(TELL_EVERY).await;
    }
}

pub(super) fn asks(act: &str, guild: i64, name: &str) -> Value {
    json!({ "act": act, "guild": guild.to_string(), "name": name })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Both sides test against this pair.
    #[test]
    fn the_key_comes_from_the_data_key_as_the_host_makes_it() {
        let config = Config {
            host_line_url: Some("https://host.example/line".into()),
            move_gate_url: Some("https://host.example/api/v10/".into()),
            move_gate_key: Some("mv1.chess.anything".into()),
            ..Config::default()
        };
        let key = DataKey::from_bytes(std::array::from_fn(|at| at as u8));
        let host = Host::new(&config, &key).unwrap().unwrap();
        assert_eq!(
            host.key,
            "sy1.chess.aH0fi8rFHExN-tfTk7iVyS9SPFfGzJqL9ra-AIUmrK4"
        );
        assert_eq!(host.url, "https://host.example/api/v10");
        for wrong in [None, Some("mv1.chess"), Some("gate.key"), Some("mv2.a.b")] {
            let config = Config {
                move_gate_key: wrong.map(str::to_owned),
                ..config.clone()
            };
            assert!(Host::new(&config, &key).unwrap().is_none(), "{wrong:?}");
        }
    }
}
