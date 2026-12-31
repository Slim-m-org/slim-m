// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy with the bot of whoever hosts this server. The bot's token never comes here: the host's
//! gate has it, and `SLIMM_MOVE_GATE_KEY` opens only the one server that was proven there. The
//! owner of that server agreed on the host's pages, so no code is typed at Discord.

mod host_says;

use slimm_discord::ids::Snowflake;
use slimm_discord_reader::Agreement;
use uuid::Uuid;

use super::connect::Wanted;
use super::live::Live;
use super::{ENDED, Imports, Options, Refusal, Status};
use crate::config::Config;
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState, NewImport};

pub use host_says::HostMove;
pub(super) use host_says::HostSays;

/// The gate, and the key it knows this Space by.
pub(super) struct Gate {
    pub url: String,
    pub key: String,
    /// The app asks the host itself for the next step, so there is no page of the host to send anybody to.
    pub has_line: bool,
}

impl Gate {
    pub fn new(config: &Config) -> Option<Self> {
        let url = config.move_gate_url.as_ref()?;
        Some(Self {
            url: url.trim_end_matches('/').to_owned(),
            key: config.move_gate_key.clone()?,
            has_line: config.host_line_url.is_some(),
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HostedFiles {
    All,
    /// The newest first, as many as there is room for.
    Newest,
    None,
}

/// What the owner of a Discord server agreed to on the host's pages.
#[derive(Debug, Clone)]
pub struct Wish {
    pub guild: Snowflake,
    pub name: String,
    /// Their account at Discord.
    pub owner: Snowflake,
    pub agreed_at_ms: i64,
    /// The address of this Space, as they were shown it.
    pub space: String,
    pub files: HostedFiles,
    pub optimize_files: bool,
}

impl Imports {
    /// For tests: the same settings, and nothing in memory.
    pub fn as_after_a_restart(&self) -> Self {
        let inner = &self.0;
        let gate = inner.gate.as_ref().map(|gate| Gate {
            url: gate.url.clone(),
            key: gate.key.clone(),
            has_line: gate.has_line,
        });
        let known = (inner.slack.clone(), inner.address.clone());
        Self::made(inner.config.clone(), known, gate)
    }

    /// The key that the host shows as well when it asks something of this Space.
    pub fn gate_key(&self) -> Option<&str> {
        self.0.gate.as_ref().map(|gate| gate.key.as_str())
    }

    /// Whether a copy reads through the gate, and not with somebody's own bot.
    pub(super) async fn is_hosted(&self, state: &AppState, id: Uuid) -> anyhow::Result<bool> {
        let Some(key) = self.gate_key() else {
            return Ok(false);
        };
        let token = state.store.discord_import_token(id).await?;
        Ok(token.as_deref() == Some(key))
    }

    /// Begins the copy or goes on with it. The host asks again whenever an answer was lost.
    pub async fn copy_hosted(
        &self,
        state: &AppState,
        by: UserId,
        wish: &Wish,
    ) -> Result<Status, Refusal> {
        let last = state.store.latest_discord_import().await?;
        let open = last.filter(|import| !import.state.is_over());
        let import = match open {
            Some(import) if self.is_wished(state, &import, wish).await? => import,
            Some(_) => return Err(Refusal::Conflict("another copy is not finished")),
            None => self.take_in(state, by, wish).await?,
        };
        if import.state == ImportState::Waiting {
            let agreement = Agreement {
                guild: wish.guild.0,
                owner: wish.owner.0,
                space: wish.space.clone(),
                agreed_at_ms: wish.agreed_at_ms,
                name: wish.name.clone(),
            };
            self.agreed(state, import.id, &agreement).await?;
        }
        // A second copy brings what is new, and a name changed since the first one stays.
        let is_later = state.store.is_later_discord_copy(import.id).await?;
        let options = Options {
            identity: !is_later,
            files: wish.files != HostedFiles::None,
            files_that_fit: wish.files == HostedFiles::Newest,
            optimize_files: wish.optimize_files,
            // Our bot asks for no right to see them.
            private_threads: false,
            ..Options::default()
        };
        match self.start(state, Some(options)).await {
            Err(_) if self.is_working(import.id).await => self.shown(state).await,
            started => started,
        }
    }

    /// The host has no say over a copy with a bot of the owner's own.
    async fn is_of_the_host(&self, state: &AppState) -> Result<(), Refusal> {
        let last = state.store.latest_discord_import().await?;
        let Some(open) = last.filter(|import| !import.state.is_over()) else {
            return Ok(());
        };
        // A copy whose key the gate refused after the end holds none.
        match state.store.discord_import_token(open.id).await? {
            Some(token) if Some(token.as_str()) != self.gate_key() => {
                Err(Refusal::Conflict("another copy is not finished"))
            }
            _ => Ok(()),
        }
    }

    pub async fn pause_hosted(&self, state: &AppState) -> Result<Status, Refusal> {
        self.is_of_the_host(state).await?;
        self.pause(state).await
    }

    pub async fn cancel_hosted(&self, state: &AppState) -> Result<Status, Refusal> {
        self.is_of_the_host(state).await?;
        self.cancel(state).await
    }

    async fn is_wished(
        &self,
        state: &AppState,
        import: &Import,
        wish: &Wish,
    ) -> anyhow::Result<bool> {
        let is_same = import.only_guild == Some(wish.guild.0 as i64);
        Ok(is_same && self.is_hosted(state, import.id).await?)
    }

    /// Signs in at the gate and writes the copy down.
    async fn take_in(&self, state: &AppState, by: UserId, wish: &Wish) -> Result<Import, Refusal> {
        const NO_GATE: Refusal = Refusal::Conflict("nobody hosts this Space with a bot");
        let key = self.gate_key().ok_or(NO_GATE)?;
        let _turn = self.0.turn.lock().await;
        self.may_begin(state).await?;
        crate::discord::settle_old_numbers(&state.store).await?;
        let only = Some(wish.guild.0 as i64);
        let reader = self.in_time(self.connect(state, key, only, Wanted::new(None)));
        let reader = reader.await?;
        let mut live = self.0.live.lock().await;
        self.may_begin(state).await?;
        let new = NewImport {
            bot_name: &reader.bot().name,
            application: reader.bot().application as i64,
            space: &wish.space,
            only_guild: only,
        };
        let turn = self.turn_to_write(state).await?;
        let made = state.store.create_discord_import(turn, by, (key, new));
        let id = made.await?;
        let id = id.ok_or(Refusal::Conflict("another copy is not finished"))?;
        self.watch(state);
        *live = Some(Live::new(id, Some(reader), self.0.code.clone()));
        super::tell::open_apps(state);
        state.store.discord_import(id).await?.ok_or(ENDED)
    }
}
