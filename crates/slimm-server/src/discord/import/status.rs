// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an admin sees of a copy, and what they can choose from.

use std::time::{Duration, Instant};

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::{Channel, Guild, Place};
use slimm_discord::reach::Reach;
use slimm_discord_reader::ReadError;
use uuid::Uuid;

use super::Imports;
use super::job::Options;
use super::privates;
use super::report::{self, Progress, Report};
use crate::state::AppState;
use crate::store::discord_import::ImportState;

/// Why something an admin asked for did not happen, in words for them.
#[derive(Debug)]
pub enum Refusal {
    /// The request does not fit the state the copy is in.
    Conflict(&'static str),
    /// Discord said no.
    Discord(String),
    Internal(anyhow::Error),
}

impl From<anyhow::Error> for Refusal {
    fn from(err: anyhow::Error) -> Self {
        Self::Internal(err)
    }
}

impl From<ReadError> for Refusal {
    fn from(err: ReadError) -> Self {
        Self::Discord(err.to_string())
    }
}

/// A copy as an admin sees it. The token is nowhere in it.
#[derive(Debug, Clone)]
pub struct Status {
    pub id: Uuid,
    pub state: &'static str,
    pub phase: &'static str,
    pub bot_name: String,
    pub guild: Option<(Snowflake, String)>,
    pub space: String,
    /// Whether that address is one whoever runs this server has set.
    pub is_settled: bool,
    /// The code the server's owner types, and for how many seconds it still works.
    pub code: Option<(String, u64)>,
    pub options: Options,
    pub problem: Option<String>,
    pub progress: Progress,
    /// How many private threads of the server have a place here, with those that are here already.
    pub private_places: i64,
    pub report: Option<Report>,
    pub created_at: i64,
    pub finished_at: Option<i64>,
}

/// A channel an admin can choose.
#[derive(Debug, Clone)]
pub struct Choice {
    pub id: Snowflake,
    pub name: String,
    pub kind: &'static str,
    pub category: Option<String>,
    pub messages: Option<u64>,
    /// Not known when Discord took too long.
    pub private_threads: Option<u64>,
    /// Somebody sees it on Discord but not its history, and does not see the copy.
    pub hides_history: bool,
}

impl Imports {
    /// The channels to choose from, largest unknown until Discord has counted.
    pub async fn choices(&self, state: &AppState) -> Result<Vec<Choice>, Refusal> {
        let import = self.open_import(state).await?;
        if import.state == ImportState::Waiting {
            return Err(Refusal::Conflict(
                "the owner of the Discord server has not agreed yet",
            ));
        }
        self.woken(state, &import).await?;
        let source = self
            .0
            .live
            .lock()
            .await
            .as_ref()
            .and_then(|live| live.source.clone());
        let source = source.ok_or(Refusal::Conflict("there is no copy going on"))?;
        source.confirm().await?;
        let guild = source.guild().await?;
        let reach = Guild::read(&guild).map(|guild| Reach::of(&guild));
        let mut channels: Vec<Channel> = source
            .channels()
            .await?
            .iter()
            .filter_map(Channel::read)
            .collect();
        channels.sort_by_key(|c| (c.position, c.id));
        let names: std::collections::HashMap<_, _> = channels
            .iter()
            .filter(|c| c.place == Place::Category)
            .map(|c| (c.id, c.name.clone()))
            .collect();
        let counts = futures_util::future::join_all(channels.iter().map(|channel| {
            let source = &source;
            async move {
                match channel.place {
                    Place::Text | Place::Voice | Place::Forum => source
                        .count(channel.id.0, (None, None))
                        .await
                        .ok()
                        .flatten(),
                    _ => None,
                }
            }
        }));
        let counts = tokio::time::timeout(Duration::from_secs(10), counts);
        let (counts, private) = tokio::join!(counts, privates::counted(&source, &channels));
        let counts = counts.unwrap_or_default();
        Ok(channels
            .into_iter()
            .enumerate()
            .filter_map(|(n, channel)| {
                Some(Choice {
                    kind: match channel.place {
                        Place::Text => "text",
                        Place::Voice => "voice",
                        Place::Forum => "forum",
                        Place::Category | Place::Thread | Place::None => return None,
                    },
                    category: channel.parent.and_then(|p| names.get(&p).cloned()),
                    hides_history: reach
                        .as_ref()
                        .is_some_and(|reach| reach.hides_history(&channel.rules)),
                    messages: counts.get(n).copied().flatten(),
                    private_threads: private.get(&channel.id).copied(),
                    id: channel.id,
                    name: channel.name,
                })
            })
            .collect())
    }

    pub(super) async fn is_working(&self, id: Uuid) -> bool {
        let live = self.0.live.lock().await;
        live.as_ref().is_some_and(|l| l.id == id && l.is_working())
    }

    /// Whether imported people appear under their own names and pictures.
    pub async fn show_names(&self, state: &AppState, shown: bool) -> anyhow::Result<()> {
        state.store.show_imported_names(shown).await
    }

    pub async fn names_shown(&self, state: &AppState) -> anyhow::Result<bool> {
        state.store.imported_names_shown().await
    }

    pub(super) async fn shown(&self, state: &AppState) -> Result<Status, Refusal> {
        let status = self.status(state).await?;
        status.ok_or(Refusal::Conflict("there is no copy"))
    }

    /// The copy that goes on, or else the last one.
    pub async fn status(&self, state: &AppState) -> anyhow::Result<Option<Status>> {
        let Some(import) = state.store.latest_discord_import().await? else {
            return Ok(None);
        };
        let code = {
            // A copy that is connecting to Discord holds this for a while; nobody waits for that.
            let live = self.0.live.try_lock();
            let code = live
                .as_ref()
                .ok()
                .and_then(|live| live.as_ref())
                .filter(|live| live.id == import.id)
                .and_then(|live| live.code.clone());
            code.and_then(|(code, until)| {
                Some((
                    code,
                    until.checked_duration_since(Instant::now())?.as_secs(),
                ))
            })
        };
        let progress = report::progress(&state.store, &import).await?;
        let private_places = privates::places(&state.store, import.guild_id).await?;
        Ok(Some(Status {
            id: import.id,
            state: import.state.as_str(),
            phase: import.phase.as_str(),
            guild: import
                .guild_id
                .map(|id| (Snowflake(id as u64), import.guild_name.clone())),
            code: code.filter(|_| import.state == ImportState::Waiting),
            options: serde_json::from_str(&import.options).unwrap_or_default(),
            report: import
                .report
                .as_deref()
                .and_then(|text| serde_json::from_str(text).ok()),
            progress,
            private_places,
            bot_name: import.bot_name,
            is_settled: self.address() == Some(import.space.as_str()),
            space: import.space,
            problem: import.problem,
            created_at: import.created_at,
            finished_at: import.finished_at,
        }))
    }
}
