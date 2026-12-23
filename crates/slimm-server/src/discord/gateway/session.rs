// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One session: this server's events as Discord's, numbered, with the last ones kept.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_discord::gateway::{Close, RequestMembers, VoiceAsk, intent, op, wants};
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::{broadcast, mpsc};
use tokio::time::Instant;

use super::events::{Outcome, Translator};
use super::line::{Line, Out};
use super::members;
use crate::discord::Discord;
use crate::discord::fault::Fault;
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::view::View;
use crate::discord::voice;
use crate::hub::{Event, Listening, Outdated};

/// How long a session waits for a bot whose connection broke.
const PATIENCE: Duration = Duration::from_secs(120);

/// What a socket tells the session.
pub(super) enum Order {
    /// A connection takes over, having seen everything up to `seen`.
    Attach {
        out: mpsc::Sender<Out>,
        /// `None` for the connection the session began on.
        seen: Option<u64>,
        reply: tokio::sync::oneshot::Sender<bool>,
    },
    Members(Box<RequestMembers>),
    /// The bot joins, changes or leaves a call.
    Voice(VoiceAsk),
    /// The bot is out of its call without having asked.
    CallEnded,
    /// Its call goes on behind a new voice connection, which this token opens.
    CallRestarted(String),
    /// Ends the session if no connection holds it.
    EndIfAlone,
    End,
}

/// What the bot asked for when it identified.
#[derive(Clone)]
pub(super) struct Terms {
    pub(super) id: String,
    pub(super) intents: u64,
    /// Whether this part of the bot is the one the server's events go to.
    pub(super) has_guild: bool,
    /// Whether it is the part private messages go to.
    pub(super) has_dms: bool,
    pub(super) origin: Origin,
}

/// What a session follows. All of it is made before the session reads anything.
pub(super) struct Heard {
    pub(super) durable: broadcast::Receiver<Event>,
    pub(super) fleeting: broadcast::Receiver<Event>,
    pub(super) numbers: Outdated,
}

pub(super) struct Session {
    pub(super) discord: Discord,
    pub(super) native: Native,
    pub(super) terms: Terms,
    heard: Heard,
    pub(super) translator: Translator,
    line: Line,
    _listening: Listening,
}

impl Session {
    pub(super) fn new((discord, native): (Discord, Native), terms: Terms, heard: Heard) -> Self {
        let bot = native.ctx().user_id;
        let share = discord.sessions.held.share_of(bot);
        let bots = discord.app.hub.listening_bots();
        let listening = bots.listen(bot, terms.has_guild, terms.has_dms);
        Self {
            _listening: listening,
            translator: Translator::default(),
            line: Line::new(share),
            discord,
            native,
            terms,
            heard,
        }
    }

    pub(super) fn view(&self) -> View {
        View::new(
            self.discord.clone(),
            &self.native,
            self.terms.origin.clone(),
        )
    }

    /// Queues an event, if the bot asked for its kind.
    pub(super) fn tell(&mut self, name: &str, data: Value, private: bool) -> anyhow::Result<()> {
        let ours = if private {
            self.terms.has_dms
        } else {
            self.terms.has_guild
        };
        let always = matches!(name, "READY" | "RESUMED" | "USER_UPDATE");
        if (ours || always) && wants(self.terms.intents, name, private) {
            self.line.push(name, data)?;
        }
        Ok(())
    }

    /// Follows the server until the bot, its token or its patience is gone.
    pub(super) async fn run(mut self, mut orders: mpsc::Receiver<Order>) {
        let last = self.follow(&mut orders).await;
        if let Some(last) = last {
            self.line.end(last);
        }
        self.discord.sessions.remove(&self.terms.id);
    }

    async fn follow(&mut self, orders: &mut mpsc::Receiver<Order>) -> Option<Out> {
        let mut check = tokio::time::interval(Duration::from_secs(5));
        let mut alone_since: Option<Instant> = None;
        loop {
            let event = tokio::select! {
                order = orders.recv() => {
                    match order {
                        None | Some(Order::End) => return Some(Out::Restart),
                        Some(Order::EndIfAlone) if self.line.is_alone() => return None,
                        Some(Order::EndIfAlone) => {}
                        Some(Order::Attach { out, seen, reply }) => {
                            let kept = self.line.attach(out, seen);
                            let _ = reply.send(kept);
                            if !kept {
                                return None;
                            }
                            alone_since = None;
                        }
                        Some(Order::Members(wanted)) => self.send_members(*wanted).await,
                        Some(Order::Voice(asked)) => self.change_call(asked).await,
                        Some(Order::CallEnded) => self.call_ended().await,
                        Some(Order::CallRestarted(token)) => self.call_restarted(&token).await,
                    }
                    continue;
                }
                _ = check.tick() => {
                    let since = *alone_since.get_or_insert_with(Instant::now);
                    if !self.line.is_alone() {
                        alone_since = None;
                    } else if since.elapsed() > PATIENCE {
                        return None;
                    }
                    continue;
                }
                () = self.heard.numbers.passed() => {
                    let bot = self.native.ctx().user_id;
                    self.discord.sessions.give_back_start(bot);
                    return Some(Out::Restart);
                }
                event = self.heard.durable.recv() => match event {
                    Ok(event) => event.into_inner(),
                    Err(RecvError::Lagged(_) | RecvError::Closed) => return Some(Out::Restart),
                },
                event = self.heard.fleeting.recv() => match event {
                    // Of these only questions while typing concern a bot here.
                    Ok(event @ Event::InteractionCreated { .. }) => event,
                    Ok(_) | Err(RecvError::Lagged(_)) => continue,
                    Err(RecvError::Closed) => return Some(Out::Restart),
                },
            };
            if self.is_revoked(&event) {
                return Some(Out::Close(Close::AuthenticationFailed));
            }
            match self.translate(event).await {
                Ok(Outcome::Go) => {}
                Ok(Outcome::Restart) => return Some(Out::Restart),
                // One event less does a bot less harm than starting over does.
                Err(error) => {
                    tracing::warn!(%error, "an event did not reach a Discord-shaped session");
                }
            }
        }
    }

    fn is_revoked(&self, event: &Event) -> bool {
        let ctx = self.native.ctx();
        match event {
            Event::SessionRevoked(session) => *session == ctx.session_id,
            Event::AccountSessionsRevoked { user_id, kept } => {
                *user_id == ctx.user_id && *kept != Some(ctx.session_id)
            }
            _ => false,
        }
    }

    fn too_soon(&mut self, wanted: &RequestMembers, wait: f64) {
        let mut meta = json!({"guild_id": wanted.guild_id});
        if let Some(nonce) = &wanted.nonce {
            meta["nonce"] = json!(nonce);
        }
        let opcode = op::REQUEST_GUILD_MEMBERS;
        let data = json!({"opcode": opcode, "retry_after": wait, "meta": meta});
        let _ = self.tell("RATE_LIMITED", data, false);
    }

    async fn change_call(&mut self, asked: VoiceAsk) {
        if !self.terms.has_guild {
            return;
        }
        let view = self.view();
        match voice::change(&view, &self.native, &self.terms.origin, asked).await {
            Ok(told) => {
                for (name, data) in told {
                    let _ = self.tell(name, data, false);
                }
            }
            Err(error) => tracing::warn!(%error, "a bot could not change its call"),
        }
    }

    async fn call_ended(&mut self) {
        let bot = self.native.ctx().user_id;
        if self.discord.calls.of(bot).is_some() {
            return;
        }
        if let Ok(state) = self.view().voice_state(bot, None).await {
            let _ = self.tell("VOICE_STATE_UPDATE", state, false);
        }
    }

    async fn call_restarted(&mut self, token: &str) {
        if !self.terms.has_guild {
            return;
        }
        if let Ok(guild) = self.view().guild_id().await {
            let server = voice::server_update(token, guild, &self.terms.origin);
            let _ = self.tell("VOICE_SERVER_UPDATE", server, false);
        }
    }

    async fn send_members(&mut self, wanted: RequestMembers) {
        if members::is_everybody(&wanted) {
            // Discord says nothing at all to a bot that did not ask for members.
            if self.terms.intents & intent::GUILD_MEMBERS == 0 {
                return;
            }
            let bot = self.native.ctx().user_id;
            let sessions = &self.discord.sessions;
            if let Err(wait) = sessions.list_members(bot, std::time::Instant::now()) {
                return self.too_soon(&wanted, wait.as_secs_f64());
            }
        }
        if let Err(Fault::Flooded { retry_after }) = self.discord.admit(self.native.ctx().user_id) {
            return self.too_soon(&wanted, retry_after);
        }
        let view = self.view();
        match members::chunks(&view, wanted, self.terms.intents).await {
            Ok(chunks) => {
                for chunk in chunks {
                    let _ = self.tell("GUILD_MEMBERS_CHUNK", chunk, false);
                }
            }
            Err(error) => tracing::warn!(?error, "a member request failed"),
        }
    }
}
