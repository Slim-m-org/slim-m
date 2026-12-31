// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an admin sees of a copy, and what they can choose from.

use std::collections::HashMap;
use std::sync::Arc;

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::{Channel, Guild, Place};
use slimm_discord::reach::Reach;
use slimm_discord_reader::{ReadError, Source};
use uuid::Uuid;

use super::Imports;
use super::connect::invite;
use super::counts::{Counts, Seen};
use super::job::Options;
use super::live::{ENDED, Live};
use super::privates;
use super::report::{self, Progress, Report};
use super::slack::ExportStatus;
use crate::arrange::Arrange as _;
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState, Origin};

/// Why something an admin asked for did not happen, in words for them.
#[derive(Debug)]
pub enum Refusal {
    /// The request does not fit the state the copy is in.
    Conflict(&'static str),
    /// Whoever asked does not own this Space any more.
    NotOwner,
    /// Discord said no.
    Discord(String),
    Read(ReadError),
    /// Whoever hosts this Space said no, or nothing.
    Host(crate::host_line::Refused),
    Internal(anyhow::Error),
}

impl From<anyhow::Error> for Refusal {
    fn from(err: anyhow::Error) -> Self {
        Self::Internal(err)
    }
}

impl From<crate::host_line::Refused> for Refusal {
    fn from(refused: crate::host_line::Refused) -> Self {
        Self::Host(refused)
    }
}

impl From<ReadError> for Refusal {
    fn from(err: ReadError) -> Self {
        Self::Read(err)
    }
}

/// A copy as an admin sees it. The token is nowhere in it.
#[derive(Debug, Clone)]
pub struct Status {
    pub id: Uuid,
    /// Where it copies from: discord or slack.
    pub origin: &'static str,
    /// The file, while there is one.
    pub export: Option<ExportStatus>,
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
    /// The same as a word for the app; docs/discord-compat/import-screens.md lists them.
    pub problem_code: Option<String>,
    /// Where the owner of the Discord server lets the bot in, while there is a token.
    pub invite: Option<String>,
    pub progress: Progress,
    /// How many private threads of the server have a place here, with those that are here already.
    pub private_places: i64,
    /// Whether it reads through the gate of whoever hosts this server.
    pub is_hosted: bool,
    /// The same, and still so after the end.
    pub bot_of_host: bool,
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
    pub private_threads: Option<u64>,
    /// Somebody sees it on Discord but not its history, and does not see the copy.
    pub hides_history: bool,
    /// One of the counts is still being made; look again.
    pub is_counting: bool,
    /// Something was copied from this server before, when this channel was not there.
    pub is_new: bool,
}

/// Why a copy that waits cannot begin.
pub(super) fn not_ready(origin: Origin) -> Refusal {
    Refusal::Conflict(match origin {
        Origin::Discord => "the owner of the Discord server has not agreed yet",
        Origin::Slack => "the export file is not read yet",
    })
}

impl Imports {
    /// The channels to choose from. What Discord has not counted yet comes with a later look.
    pub async fn choices(&self, state: &AppState) -> Result<Vec<Choice>, Refusal> {
        let import = self.open_import(state).await?;
        if import.state == ImportState::Waiting {
            return Err(not_ready(import.origin));
        }
        let import = self.woken(state).await?;
        let source = {
            let live = self.0.live.lock().await;
            live.as_ref().and_then(|live| live.source.clone())
        };
        let source = source.ok_or(ENDED)?;
        if let Err(err) = source.confirm().await {
            let is_by = |live: &Live| {
                live.source
                    .as_ref()
                    .is_some_and(|s| Arc::ptr_eq(s, &source))
            };
            return Err(self.lost(state, import.id, err, is_by).await?);
        }
        let guild = source.guild().await?;
        let reach = Guild::read(&guild).map(|guild| Reach::of(&guild));
        let mut channels: Vec<Channel> = source
            .channels()
            .await?
            .iter()
            .filter_map(Channel::read)
            .collect();
        channels.arrange_by_key(|c| (c.position, c.id));
        let names: HashMap<_, _> = channels
            .iter()
            .filter(|c| c.place == Place::Category)
            .map(|c| (c.id, c.name.clone()))
            .collect();
        let guild = import.guild_id.unwrap_or(0);
        let before = state.store.discord_channels_known_before(guild).await?;
        let mut seen = self.count(import.id, &source, &channels, &before).await?;
        seen.wait().await;
        let choice = |channel: Channel| {
            let (messages, private_threads, is_counting) = seen.of(&channel);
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
                is_new: !before.is_empty() && !before.contains_key(&channel.id),
                messages,
                private_threads,
                is_counting,
                id: channel.id,
                name: channel.name,
            })
        };
        Ok(channels.into_iter().filter_map(choice).collect())
    }

    /// The counts that are being made, or new ones when there are none or they are old.
    async fn count(
        &self,
        id: Uuid,
        source: &Arc<dyn Source>,
        channels: &[Channel],
        before: &HashMap<Snowflake, i64>,
    ) -> Result<Seen, Refusal> {
        let mut live = self.0.live.lock().await;
        let live = live.as_mut().filter(|live| live.id == id);
        let live = live.ok_or(ENDED)?;
        // It asks Discord for the same numbers, and reading matters more.
        if live.is_working() {
            return Ok(Seen::nothing());
        }
        if live.counts.as_ref().is_none_or(Counts::is_old) {
            live.counts = None;
        }
        let begin = || Counts::begin(source.clone(), channels, before);
        Ok(live.counts.get_or_insert_with(begin).seen())
    }

    /// Whether imported people appear under their own names and pictures.
    pub async fn show_names(&self, state: &AppState, shown: bool) -> Result<(), Refusal> {
        let turn = self.turn_to_write(state).await?;
        state.store.show_imported_names(turn, shown).await?;
        state.hub.imported_people_changed();
        Ok(())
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
        match state.store.latest_discord_import().await? {
            Some(import) => Ok(Some(self.status_of(state, import).await?)),
            None => Ok(None),
        }
    }

    /// The last copy with a report whose server is still here, whatever became of a newer one;
    /// without any report the last that brought messages. None while a copy goes on.
    pub async fn last_copy(&self, state: &AppState) -> anyhow::Result<Option<Status>> {
        let newest = state.store.latest_discord_import().await?;
        if !newest.is_some_and(|import| import.state.is_over()) {
            return Ok(None);
        }
        match state.store.last_copy_from_discord().await? {
            Some(import) => Ok(Some(self.status_of(state, import).await?)),
            None => Ok(None),
        }
    }

    async fn status_of(&self, state: &AppState, import: Import) -> anyhow::Result<Status> {
        let code = self.0.code.of(import.id);
        let seen = self.0.activity.seen(import.id);
        let mut progress = report::progress(&state.store, &import, &seen).await?;
        if import.state == ImportState::Running {
            progress.waiting_for = self.0.patience.told();
        }
        let is_hosted = self.is_hosted(state, import.id).await?;
        let private_places = privates::places(&state.store, import.guild_id).await?;
        let options: Options = serde_json::from_str(&import.options).unwrap_or_default();
        let report = report::of(&state.store, &import).await?;
        Ok(Status {
            id: import.id,
            origin: import.origin.as_str(),
            export: self.export_status(state, &import).await?,
            state: import.state.as_str(),
            phase: import.phase.as_str(),
            guild: import
                .guild_id
                .map(|id| (Snowflake(id as u64), import.guild_name.clone())),
            code: code.filter(|_| import.state == ImportState::Waiting),
            bot_of_host: is_hosted || options.hosted,
            options,
            report,
            progress,
            private_places,
            is_hosted,
            bot_name: import.bot_name,
            is_settled: self.address() == Some(import.space.as_str()),
            space: import.space,
            problem: import.problem.map(|words| import.origin.told(&words)),
            problem_code: import.problem_code,
            invite: import
                .application
                .filter(|_| import.has_token && !is_hosted)
                .map(invite),
            created_at: import.created_at,
            finished_at: import.finished_at,
        })
    }
}
