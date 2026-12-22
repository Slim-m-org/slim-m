// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One session: this server's events as Discord's, numbered, with the last ones kept.

use std::collections::VecDeque;
use std::sync::Arc;
use std::time::Duration;

use serde_json::{Value, json};
use slimm_discord::gateway::{Close, Frame, RequestMembers, wants};
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::{broadcast, mpsc};
use tokio::time::Instant;

use super::events::{Outcome, Translator};
use super::members;
use crate::discord::Discord;
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::view::View;
use crate::hub::Event;

/// How long a session waits for a bot whose connection broke.
const PATIENCE: Duration = Duration::from_secs(120);
/// How much is kept to be sent again. Past either, a bot has to start over.
const KEPT_FRAMES: usize = 1000;
const KEPT_BYTES: usize = 8 * 1024 * 1024;
/// More than ever waits at once: everything kept, and a burst on top.
const LINE: usize = KEPT_FRAMES + 512;

/// What a session tells the socket it is attached to.
pub(super) enum Out {
    Frame(Arc<str>),
    /// Ends the connection for good.
    Close(Close),
    /// The bot is to connect again and, as this session is over, to start afresh.
    Restart,
}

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

pub(super) struct Session {
    pub(super) discord: Discord,
    pub(super) native: Native,
    pub(super) terms: Terms,
    pub(super) durable: broadcast::Receiver<Event>,
    pub(super) fleeting: broadcast::Receiver<Event>,
    pub(super) translator: Translator,
    line: Line,
}

/// Numbered frames on their way out.
#[derive(Default)]
struct Line {
    seq: u64,
    kept: VecDeque<(u64, Arc<str>)>,
    kept_bytes: usize,
    out: Option<mpsc::Sender<Out>>,
}

impl Line {
    fn push(&mut self, name: &str, data: Value) -> anyhow::Result<()> {
        self.seq += 1;
        let frame: Arc<str> = serde_json::to_string(&Frame::event(name, self.seq, data))?.into();
        self.kept_bytes += frame.len();
        self.kept.push_back((self.seq, frame.clone()));
        while self.kept.len() > KEPT_FRAMES || self.kept_bytes > KEPT_BYTES {
            let Some((_, old)) = self.kept.pop_front() else {
                break;
            };
            self.kept_bytes -= old.len();
        }
        // A connection too slow to take it is let go; the bot resumes on another.
        let sent = self.out.as_ref().map(|out| out.try_send(Out::Frame(frame)));
        if sent.is_some_and(|sent| sent.is_err()) {
            self.out = None;
        }
        Ok(())
    }

    /// Sends again what the bot has not seen, and that this was all of it.
    /// False when some of it is no longer kept.
    fn attach(&mut self, out: mpsc::Sender<Out>, before: Option<u64>) -> bool {
        let seen = before.unwrap_or(0);
        let oldest = self.kept.front().map_or(self.seq + 1, |(seq, _)| *seq);
        if seen > self.seq || seen + 1 < oldest {
            return false;
        }
        for (_, frame) in self.kept.iter().filter(|(seq, _)| *seq > seen) {
            if out.try_send(Out::Frame(frame.clone())).is_err() {
                return false;
            }
        }
        if before.is_some() {
            // Numbered like the last event: it is none of its own, and some libraries want a number.
            let resumed = Frame::event("RESUMED", self.seq, json!({"_trace": []}));
            let Ok(resumed) = serde_json::to_string(&resumed) else {
                return false;
            };
            if out.try_send(Out::Frame(resumed.into())).is_err() {
                return false;
            }
        }
        self.out = Some(out);
        true
    }

    fn is_alone(&self) -> bool {
        self.out.as_ref().is_none_or(mpsc::Sender::is_closed)
    }
}

pub(super) fn line() -> (mpsc::Sender<Out>, mpsc::Receiver<Out>) {
    mpsc::channel(LINE)
}

impl Session {
    pub(super) fn new(
        (discord, native): (Discord, Native),
        terms: Terms,
        (durable, fleeting): (broadcast::Receiver<Event>, broadcast::Receiver<Event>),
    ) -> Self {
        Self {
            translator: Translator::default(),
            line: Line::default(),
            discord,
            native,
            terms,
            durable,
            fleeting,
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
        let always = matches!(
            name,
            "READY" | "RESUMED" | "INTERACTION_CREATE" | "USER_UPDATE"
        );
        if (ours || always) && wants(self.terms.intents, name, private) {
            self.line.push(name, data)?;
        }
        Ok(())
    }

    /// Follows the server until the bot, its token or its patience is gone.
    pub(super) async fn run(mut self, mut orders: mpsc::Receiver<Order>) {
        let last = self.follow(&mut orders).await;
        if let (Some(out), Some(last)) = (self.line.out.take(), last) {
            let _ = out.try_send(last);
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
                event = self.durable.recv() => match event {
                    Ok(event) => event.into_inner(),
                    Err(RecvError::Lagged(_) | RecvError::Closed) => return Some(Out::Restart),
                },
                event = self.fleeting.recv() => match event {
                    // Of these only interactions concern a bot here; losing others costs nothing.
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
                Err(error) => {
                    tracing::warn!(%error, "an event did not reach a Discord-shaped session");
                    return Some(Out::Restart);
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

    async fn send_members(&mut self, wanted: RequestMembers) {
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

#[cfg(test)]
mod tests {
    use super::*;

    fn drain(from: &mut mpsc::Receiver<Out>) -> usize {
        std::iter::from_fn(|| from.try_recv().ok()).count()
    }

    #[test]
    fn a_returning_bot_gets_exactly_what_it_missed() {
        let mut held = Line::default();
        for n in 0..5 {
            held.push("E", json!(n)).unwrap();
        }
        let (out, mut from) = line();
        assert!(held.attach(out, Some(3)));
        assert_eq!(
            drain(&mut from),
            3,
            "the two it missed, and that this was all"
        );
        held.push("E", json!(5)).unwrap();
        assert_eq!(drain(&mut from), 1);
    }

    #[test]
    fn what_is_no_longer_kept_cannot_be_resumed() {
        let mut held = Line::default();
        for n in 0..KEPT_FRAMES + 2 {
            held.push("E", json!(n)).unwrap();
        }
        assert!(!held.attach(line().0, Some(1)));
        assert!(held.attach(line().0, Some(2)));
        assert!(!held.attach(line().0, Some(held.seq + 1)));
    }

    #[test]
    fn a_connection_that_stops_reading_is_let_go() {
        let mut held = Line::default();
        let (out, _unread) = line();
        assert!(held.attach(out, None));
        for n in 0..=LINE {
            held.push("E", json!(n)).unwrap();
        }
        assert!(held.is_alone());
    }
}
