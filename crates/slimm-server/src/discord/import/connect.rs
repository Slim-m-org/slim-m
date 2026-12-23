// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reaching Discord with the bot's token: the first time, after a restart, and with a new
//! token once Discord refuses the old one.

use std::sync::Arc;

use slimm_discord_reader::{Agreement, Config as ReaderConfig, ReadError, Reader, Token};
use uuid::Uuid;

use super::problem::{Problem, TOKEN_REFUSED};
use super::{Imports, Live, Refusal, Status};
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState};

const NO_CONTENT: &str = "turn on Message Content Intent for the bot in Discord's developer portal, or every message would be empty";

/// Where the owner of a Discord server lets the bot in. As its administrator it sees every channel.
pub(super) fn invite(application: i64) -> String {
    let id = application as u64;
    format!(
        "https://discord.com/oauth2/authorize?client_id={id}&scope=bot+applications.commands&permissions=8"
    )
}

impl Imports {
    /// Signs the bot in, which has to see what messages say.
    pub(super) async fn connect(
        &self,
        token: &str,
        only: Option<i64>,
    ) -> Result<Arc<Reader>, ReadError> {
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

    /// [`Self::connect`] with a token somebody just typed.
    pub(super) async fn connect_new(
        &self,
        token: &str,
        only: Option<i64>,
    ) -> Result<Arc<Reader>, Refusal> {
        let reader = self.connect(token, only).await?;
        if !reader.bot().reads_content {
            return Err(Refusal::Discord(NO_CONTENT.to_owned()));
        }
        Ok(reader)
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
        *live = Some(self.attach(state, import, reader).await?);
        Ok(())
    }

    /// Goes on under the agreement given earlier, if there is one.
    async fn attach(
        &self,
        state: &AppState,
        import: &Import,
        reader: Arc<Reader>,
    ) -> Result<Live, ReadError> {
        let mut new = Live::new(import.id, reader, self.0.code.clone());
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
        Ok(new)
    }

    /// [`Self::wake`], where an agreement that is over ends the copy for good.
    pub(super) async fn woken(
        &self,
        state: &AppState,
        live: &mut Option<Live>,
        import: &Import,
    ) -> Result<(), Refusal> {
        match self.wake(state, live, import).await {
            Err(Refusal::Read(err)) => Err(self.lost(state, live, import.id, err).await?),
            other => other,
        }
    }

    /// What a refusal of Discord means for the copy, and what to answer.
    pub(super) async fn lost(
        &self,
        state: &AppState,
        live: &mut Option<Live>,
        id: Uuid,
        err: ReadError,
    ) -> anyhow::Result<Refusal> {
        match err {
            ReadError::Token => {
                self.ask_for_token(state, live, id).await?;
                Ok(Refusal::Conflict(
                    "Discord does not accept the bot's token any more",
                ))
            }
            ReadError::Ended(end) => {
                let why = Problem::from(end);
                let store = &state.store;
                store
                    .end_discord_import(id, ImportState::Failed, Some(why.kept()), None)
                    .await?;
                Ok(Refusal::Conflict("the copy has ended"))
            }
            err => Ok(Refusal::Read(err)),
        }
    }

    /// The dead token goes, and the copy waits where it is until somebody types another.
    pub(super) async fn ask_for_token(
        &self,
        state: &AppState,
        live: &mut Option<Live>,
        id: Uuid,
    ) -> anyhow::Result<()> {
        let why = Problem::from(ReadError::Token);
        state.store.refuse_discord_token(id, why.kept()).await?;
        if live.as_ref().is_some_and(|live| live.id == id) {
            *live = None;
        }
        Ok(())
    }

    /// Goes on with another token of the same bot. Whatever is wrong with it changes nothing.
    pub async fn give_token(&self, state: &AppState, token: &str) -> Result<Status, Refusal> {
        let mut live = self.0.live.lock().await;
        let import = self.open_import(state).await?;
        if import.problem_code.as_deref() != Some(TOKEN_REFUSED) {
            return Err(Refusal::Conflict("the copy does not need another token"));
        }
        let reader = self.connect_new(token, import.only_guild).await?;
        let application = reader.bot().application as i64;
        if import.application.is_some_and(|known| known != application) {
            return Err(Refusal::Conflict("that token belongs to another bot"));
        }
        let new = self.attach(state, &import, reader).await?;
        let taken = state.store.renew_discord_token(import.id, token).await?;
        if !taken {
            return Err(Refusal::Conflict("there is no copy going on"));
        }
        let new = live.insert(new);
        if import.state == ImportState::Waiting {
            self.offer(state, new, &import.space);
        }
        drop(live);
        match import.state {
            ImportState::Paused => self.start(state, None).await,
            _ => self.shown(state).await,
        }
    }
}
