// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One session: this server's events as Discord's, numbered, with the last ones kept.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_discord::gateway::{Close, RequestMembers, VoiceAsk, intent, op, wants};
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::{broadcast, mpsc, oneshot};
use tokio::time::Instant;

use super::events::{Outcome, Translator};
use super::leftovers::{Ended, Lately, asked};
use super::line::{Line, Out};
use super::waiting::Waiting;
use super::{members, ready};
use crate::discord::Discord;
use crate::discord::fault::Fault;
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::view::{AuditSight, View};
use crate::discord::voice;
use crate::hub::{Event, Listening, Outdated};
use crate::store::AuditLine;

/// How long the server is gone for a bot told of it anew. Some delete what they keep about it
/// and make it again in two tasks side by side, and with no time between, the deletion may end last.
const AWAY: Duration = Duration::from_secs(1);

async fn due(at: Option<Instant>) {
    match at {
        Some(at) => tokio::time::sleep_until(at).await,
        None => std::future::pending().await,
    }
}

/// What a socket tells the session.
pub(super) enum Order {
    /// A connection takes over, having seen everything up to `seen`.
    Attach {
        out: mpsc::Sender<Out>,
        /// `None` for the connection the session began on.
        seen: Option<u64>,
        reply: oneshot::Sender<bool>,
    },
    Members(Box<RequestMembers>),
    /// The bot has every frame up to this one.
    Seen(u64),
    /// An ended session of the bot left something behind.
    TakeOver,
    /// The bot joins, changes or leaves a call.
    Voice(VoiceAsk),
    /// Somebody waits until everything published by now is on the bot's connection.
    CatchUp(oneshot::Sender<()>),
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
    /// With more members than this it is told of a part and asks for the rest.
    pub(super) large: usize,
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
    pub(super) lately: Lately,
    listening: Listening,
    waiting: Waiting,
}

/// The next audit line, or never for a bot that did not ask for them.
async fn next_line(audit: &mut Option<broadcast::Receiver<AuditLine>>) -> Option<AuditLine> {
    match audit {
        Some(lines) => match lines.recv().await {
            Ok(line) => Some(line),
            Err(RecvError::Lagged(_)) => None,
            Err(RecvError::Closed) => std::future::pending().await,
        },
        None => std::future::pending().await,
    }
}

impl Session {
    pub(super) fn new((discord, native): (Discord, Native), terms: Terms, heard: Heard) -> Self {
        let bot = native.ctx().user_id;
        let share = discord.sessions.held.share_of(bot);
        let bots = discord.app.hub.listening_bots();
        let listening = bots.listen(bot, terms.has_guild, terms.has_dms);
        Self {
            listening,
            translator: Translator::default(),
            line: Line::new(share),
            waiting: Waiting::default(),
            lately: Lately::default(),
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

    fn is_ours(&self, private: bool) -> bool {
        match private {
            true => self.terms.has_dms,
            false => self.terms.has_guild,
        }
    }

    /// Remembers a command or press that was just queued, in case the bot never gets it.
    pub(super) fn remember(&mut self, event: &Event, private: bool) {
        if asked(event).is_some() && self.is_ours(private) {
            let seq = self.line.seq();
            self.lately.add(event.clone(), seq, private);
        }
    }

    /// Queues an event, if the bot asked for its kind.
    pub(super) fn tell(&mut self, name: &str, data: Value, private: bool) -> anyhow::Result<()> {
        let ours = self.is_ours(private);
        let always = matches!(name, "READY" | "RESUMED" | "USER_UPDATE");
        if (ours || always) && wants(self.terms.intents, name, private) {
            self.line.push(name, data)?;
        }
        Ok(())
    }

    /// Follows the server until the bot, its token or its patience is gone.
    pub(super) async fn run(mut self, mut orders: mpsc::Receiver<Order>) {
        self.take_over().await;
        let audit = self.follow_audit().await;
        let last = self.follow(&mut orders, audit).await;
        let sessions = &self.discord.sessions;
        let bot = self.native.ctx().user_id;
        let ended = Ended {
            id: &self.terms.id,
            sent: self.line.seq(),
        };
        // Before the bot can learn of the end, so that its RESUME finds what is left.
        let left = !sessions.is_leaving(&self.terms.id)
            && sessions.leftovers.leave(bot, &ended, self.lately);
        if let Some(last) = last {
            self.line.end(last);
        }
        sessions.remove(&self.terms.id);
        if left {
            for other in sessions.others(&self.terms.id, bot) {
                let _ = other.try_send(Order::TakeOver);
            }
        }
    }

    /// Tells the bot what an earlier session of it was told and may never have got.
    async fn take_over(&mut self) {
        let bot = self.native.ctx().user_id;
        let parts = (self.terms.has_guild, self.terms.has_dms);
        let leftovers = &self.discord.sessions.leftovers;
        for event in leftovers.take(bot, parts, &self.lately) {
            let Some((id, _)) = asked(&event) else {
                continue;
            };
            let answered = self.discord.app.store.discord_answer(id).await;
            if !matches!(answered, Ok(None)) {
                continue;
            }
            if let Err(error) = self.translate(event.clone()).await {
                tracing::warn!(%error, "a command was not handed on to a bot's new session");
            }
            self.lately.is_second(&event);
        }
    }

    /// The bot has every frame up to `seq`. A number never reached here is not this session's.
    fn saw(&mut self, seq: u64) {
        if seq > self.line.seq() {
            return;
        }
        let news = self.lately.seen(seq);
        let bot = self.native.ctx().user_id;
        self.discord.sessions.leftovers.had(bot, news);
    }

    async fn follow_audit(&self) -> Option<broadcast::Receiver<AuditLine>> {
        if self.terms.intents & intent::GUILD_MODERATION == 0 || !self.terms.has_guild {
            return None;
        }
        let feed = &self.discord.sessions.audit;
        let found = feed.follow(&self.discord.app.store).await;
        found
            .inspect_err(|error| tracing::warn!(%error, "a bot is not told of the audit log"))
            .ok()
    }

    /// Whether the bot may read this line is asked again for every one: its rights change.
    async fn tell_audit(&mut self, line: AuditLine) -> anyhow::Result<()> {
        let view = self.view();
        let rights = view.store().base_permissions(view.bot()).await?;
        if !AuditSight::of(rights).sees(&line) {
            return Ok(());
        }
        let guild = view.guild_id().await?;
        for entry in view.audit_entries(vec![line]).await? {
            let mut data = serde_json::to_value(entry)?;
            data["guild_id"] = json!(guild);
            self.tell("GUILD_AUDIT_LOG_ENTRY_CREATE", data, false)?;
        }
        Ok(())
    }

    async fn follow(
        &mut self,
        orders: &mut mpsc::Receiver<Order>,
        mut audit: Option<broadcast::Receiver<AuditLine>>,
    ) -> Option<Out> {
        let mut check = tokio::time::interval(Duration::from_secs(5));
        let mut alone_since: Option<Instant> = None;
        let mut back_at: Option<Instant> = None;
        loop {
            self.waiting.tell(&self.line);
            let event = tokio::select! {
                order = orders.recv() => {
                    match order {
                        None | Some(Order::End) => return Some(Out::Restart),
                        Some(Order::EndIfAlone) if self.line.is_alone() => return None,
                        Some(Order::EndIfAlone) => {}
                        Some(Order::Attach { out, seen, reply }) => {
                            self.saw(seen.unwrap_or(0));
                            let kept = self.line.attach(out, seen);
                            let _ = reply.send(kept);
                            if !kept {
                                return None;
                            }
                            alone_since = None;
                        }
                        Some(Order::Seen(seq)) => self.saw(seq),
                        Some(Order::TakeOver) => self.take_over().await,
                        Some(Order::Members(wanted)) => self.send_members(*wanted).await,
                        Some(Order::Voice(asked)) => self.change_call(asked).await,
                        // Dropped for a bot that is away: nobody waits for that.
                        Some(Order::CatchUp(_)) if self.line.is_alone() => {}
                        Some(Order::CatchUp(asked)) => {
                            self.waiting.add(self.heard.durable.len(), asked);
                        }
                        Some(Order::CallEnded) => self.call_ended().await,
                        Some(Order::CallRestarted(token)) => self.call_restarted(&token).await,
                    }
                    continue;
                }
                _ = check.tick() => {
                    let since = *alone_since.get_or_insert_with(Instant::now);
                    let patience = self.discord.sessions.patience(&self.terms.id);
                    if !self.line.is_alone() {
                        alone_since = None;
                    } else if since.elapsed() > patience {
                        return None;
                    }
                    continue;
                }
                () = self.heard.numbers.passed() => {
                    let bot = self.native.ctx().user_id;
                    self.discord.sessions.give_back_start(bot);
                    return Some(Out::Restart);
                }
                () = self.listening.announced() => {
                    match self.tell_left().await {
                        Ok(()) => back_at = Some(Instant::now() + AWAY),
                        Err(error) => tracing::warn!(%error, "a bot was not told that it left"),
                    }
                    continue;
                }
                () = due(back_at) => {
                    back_at = None;
                    if let Err(error) = ready::tell_server(self, None).await {
                        tracing::warn!(%error, "a bot was not told of the server once more");
                    }
                    continue;
                }
                line = next_line(&mut audit) => {
                    if let Some(line) = line
                        && let Err(error) = self.tell_audit(line).await
                    {
                        tracing::warn!(%error, "an audit log entry did not reach a bot");
                    }
                    continue;
                }
                event = self.heard.durable.recv() => match event {
                    Ok(event) => {
                        self.waiting.taken += 1;
                        event.into_inner()
                    }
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
                if self.discord.sessions.is_leaving(&self.terms.id) {
                    let _ = self.tell_left().await;
                }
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

    pub(super) async fn tell_left(&mut self) -> anyhow::Result<()> {
        // With `unavailable` a library takes it for an outage and says nothing to the bot.
        let guild = json!({"id": self.view().guild_id().await?});
        self.tell("GUILD_DELETE", guild, false)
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
        let from = (&self.terms.origin, self.terms.id.as_str());
        match voice::change(&view, &self.native, from, asked).await {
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
        if let Ok(mut state) = self.view().voice_state(bot, None).await {
            state["session_id"] = json!(self.terms.id);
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
