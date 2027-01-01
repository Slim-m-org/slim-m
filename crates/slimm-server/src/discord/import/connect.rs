// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reaching Discord with the bot's token: the first time, after a restart, and with a new
//! token once Discord refuses the old one.

use std::sync::Arc;

use slimm_discord_reader::{Agreement, Config as ReaderConfig, ReadError, Reader, Source, Token};
use uuid::Uuid;

use super::live::{ENDED, Live};
use super::problem::Problem;
use super::{Imports, Refusal, Status};
use crate::discord::owner_stop::on_stop;
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState, Origin};

const NO_CONTENT: &str = "turn on Message Content Intent for the bot in Discord's developer portal, or every message would be empty";

const NO_ANSWER: &str =
    "Discord does not answer or asks to wait. Nothing was changed; try again in a few minutes.";

/// Where the owner of a Discord server lets the bot in. As its administrator it sees every channel.
pub(in crate::discord) fn invite(application: i64) -> String {
    let id = application as u64;
    format!(
        "https://discord.com/oauth2/authorize?client_id={id}&scope=bot+applications.commands&permissions=8"
    )
}

/// What a token has to be good for.
pub(super) struct Wanted {
    /// Of this bot, if one is known.
    application: Option<i64>,
    /// A copy that began already pauses with its own words when the bot may not read messages.
    needs_content: bool,
}

impl Wanted {
    /// For a token somebody just typed.
    pub fn new(application: Option<i64>) -> Self {
        Self {
            application,
            needs_content: true,
        }
    }
}

/// Goes on under the agreement given earlier, if there is one.
async fn open(reader: &Arc<Reader>, import: &Import) -> Result<Option<Arc<dyn Source>>, ReadError> {
    let (Some(guild), Some(owner), Some(at)) = (import.guild_id, import.owner_id, import.agreed_at)
    else {
        return Ok(None);
    };
    let agreement = Agreement {
        guild: guild as u64,
        owner: owner as u64,
        space: import.space.clone(),
        agreed_at_ms: at,
        name: import.guild_name.clone(),
    };
    reader.open(&agreement).await.map(Some)
}

impl Imports {
    /// Signs the bot in.
    pub(super) async fn connect(
        &self,
        state: &AppState,
        token: &str,
        only: Option<i64>,
        wanted: Wanted,
    ) -> Result<Arc<Reader>, Refusal> {
        let config = ReaderConfig {
            only_guild: only.map(|id| id as u64).or(self.0.config.only_guild),
            application: wanted.application.map(|id| id as u64),
            needs_content: wanted.needs_content,
            ..self.0.config.clone()
        };
        let config = match &self.0.gate {
            Some(gate) if gate.key == token => ReaderConfig {
                api: gate.url.clone(),
                ..config
            },
            _ => config,
        };
        let connected = Reader::connect_with(Token::new(token), config, on_stop(state)).await;
        connected.map_err(|err| match err {
            ReadError::NoContent => Refusal::Discord(NO_CONTENT.to_owned()),
            ReadError::OtherBot => Refusal::Conflict("that token belongs to another bot"),
            err => Refusal::Read(err),
        })
    }

    /// Signs in or looks at the server, but not for ever: nobody else can meanwhile, and a request
    /// ends after 30 seconds.
    pub(super) async fn in_time<T>(
        &self,
        what: impl Future<Output = Result<T, Refusal>>,
    ) -> Result<T, Refusal> {
        let done = tokio::time::timeout(self.0.config.sign_in_within, what).await;
        done.unwrap_or_else(|_| Err(Refusal::Discord(NO_ANSWER.to_owned())))
    }

    /// Does something at Discord for a copy, but not longer than until somebody cancels it.
    async fn unless_cancelled<T>(
        &self,
        what: impl Future<Output = Result<T, Refusal>>,
    ) -> Result<T, Refusal> {
        tokio::select! {
            done = self.in_time(what) => done,
            () = self.0.cancelled.notified() => Err(ENDED),
        }
    }

    /// Connects again after a restart, and asks who owns the server now.
    async fn wake(&self, state: &AppState, import: &Import) -> Result<(), Refusal> {
        if import.origin == Origin::Slack {
            return self.wake_slack(state, import).await;
        }
        let reader = {
            let live = self.0.live.lock().await;
            match live.as_ref().filter(|live| live.id == import.id) {
                Some(live) if live.source.is_some() || import.agreed_at.is_none() => return Ok(()),
                live => live.and_then(|live| live.reader.clone()),
            }
        };
        // The owner agreed since the bot signed in.
        if let Some(reader) = reader {
            let source = self
                .unless_cancelled(async { Ok(open(&reader, import).await?) })
                .await?;
            let mut live = self.0.live.lock().await;
            let live = live.as_mut().filter(|live| live.id == import.id);
            if let (Some(live), Some(source)) = (live, source) {
                self.listen(state, live, source);
            }
            return Ok(());
        }
        let token = state.store.discord_import_token(import.id).await?;
        let token = token.ok_or(Refusal::Conflict("the bot's token is gone"))?;
        let wanted = Wanted {
            application: import.application,
            needs_content: false,
        };
        let connecting = async {
            let reader = self
                .connect(state, &token, import.only_guild, wanted)
                .await?;
            Ok(self.attach(state, import, reader).await?)
        };
        let new = self.unless_cancelled(connecting).await?;
        self.keep(state, new).await
    }

    async fn attach(
        &self,
        state: &AppState,
        import: &Import,
        reader: Arc<Reader>,
    ) -> Result<Live, ReadError> {
        let source = open(&reader, import).await?;
        let mut new = Live::new(import.id, Some(reader), self.0.code.clone());
        if let Some(source) = source {
            self.listen(state, &mut new, source);
        }
        Ok(new)
    }

    /// Sees to it that the bot of the copy is signed in. An agreement that is over ends the copy
    /// for good.
    pub(super) async fn woken(&self, state: &AppState) -> Result<Import, Refusal> {
        let _turn = self.0.turn.lock().await;
        let import = self.open_import(state).await?;
        match self.wake(state, &import).await {
            Ok(()) => Ok(import),
            // Nobody else signs in meanwhile, so it is about the token that is there.
            Err(Refusal::Read(err)) => Err(self.lost(state, import.id, err, |_| true).await?),
            Err(other) => Err(other),
        }
    }

    /// What a refusal of Discord means for the copy, and what to answer. `is_by` says whether the
    /// bot that is signed in is the one Discord refused.
    pub(super) async fn lost(
        &self,
        state: &AppState,
        id: Uuid,
        err: ReadError,
        is_by: impl Fn(&Live) -> bool,
    ) -> Result<Refusal, Refusal> {
        match err {
            ReadError::Token => {
                self.ask_for_token(state, id, is_by).await?;
                Ok(Refusal::Conflict(
                    "Discord does not accept the bot's token any more",
                ))
            }
            ReadError::Ended(end) => {
                let why = Problem::from(end);
                let end = (ImportState::Failed, Some(why));
                self.finish(state, id, end).await?;
                Ok(ENDED)
            }
            err => Ok(Refusal::Read(err)),
        }
    }

    /// The dead token goes, and the copy waits where it is until somebody types another. Has
    /// somebody done so already, a late word about the old one changes nothing.
    pub(super) async fn ask_for_token(
        &self,
        state: &AppState,
        id: Uuid,
        is_by: impl Fn(&Live) -> bool,
    ) -> anyhow::Result<()> {
        let mut live = self.0.live.lock().await;
        if live.as_ref().is_some_and(|live| !is_by(live)) {
            return Ok(());
        }
        let why = Problem::from(ReadError::Token);
        if state.store.refuse_discord_token(id, why.kept()).await? {
            super::tell::owner(state, id);
        }
        live.take_if(|live| live.id == id);
        Ok(())
    }

    /// Goes on with another token of the same bot. Whatever is wrong with it changes nothing.
    pub async fn give_token(&self, state: &AppState, token: &str) -> Result<Status, Refusal> {
        let turn = self.0.turn.lock().await;
        let import = self.open_import(state).await?;
        if import.origin == Origin::Slack {
            return Err(super::NO_BOT);
        }
        if import.has_token {
            return Err(Refusal::Conflict("the copy does not need another token"));
        }
        let application = import.application;
        let application = application.ok_or(Refusal::Conflict("it is not known whose token"))?;
        let connecting = async {
            let wanted = Wanted::new(Some(application));
            let reader = self
                .connect(state, token, import.only_guild, wanted)
                .await?;
            Ok(self.attach(state, &import, reader).await?)
        };
        let mut new = match self.unless_cancelled(connecting).await {
            // The agreement ended while nobody listened.
            Err(Refusal::Read(err @ ReadError::Ended(_))) => {
                return Err(self.lost(state, import.id, err, |_| true).await?);
            }
            connected => connected?,
        };
        let mut live = self.0.live.lock().await;
        let turn_to_write = self.turn_to_write(state).await?;
        let renewed = state
            .store
            .renew_discord_token(turn_to_write, import.id, token);
        if !renewed.await? {
            return Err(ENDED);
        }
        if import.state == ImportState::Waiting {
            let reader = new.reader.clone().ok_or(ENDED)?;
            self.offer(state, &mut new, (&reader, &import.space));
        }
        *live = Some(new);
        drop((live, turn));
        super::tell::open_apps(state);
        match import.state {
            ImportState::Paused => self.start(state, None).await,
            _ => self.shown(state).await,
        }
    }
}
