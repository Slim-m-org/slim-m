// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One call's connection to the bridge. The server opens it, so the bridge needs no way in here.

use std::sync::Arc;
use std::time::Duration;

use axum::http::Method;
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::net::TcpStream;
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::watch;
use tokio::task::JoinSet;
use tokio::time::Instant;
use uuid::Uuid;
use ws_client::tungstenite::Message;
use ws_client::tungstenite::client::IntoClientRequest;
use ws_client::{MaybeTlsStream, WebSocketStream};

use super::{Call, Leaving, Phase, Ticket};
use crate::config::BridgeSettings;
use crate::discord::Discord;
use crate::discord::ids::Ids;
use crate::discord::native::Native;
use crate::hub::{Event, moves_permissions};
use crate::ids::UserId;
use crate::voice::Grants;

pub(super) type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

const CONNECT_TIME: Duration = Duration::from_secs(5);
/// How long to wait before each attempt to set a broken call up again. The first pause is short
/// because discord.js bots commonly give a lost connection five seconds.
const PAUSES: [Duration; 6] = [
    Duration::from_millis(250),
    Duration::from_millis(750),
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(4),
    Duration::from_secs(8),
];
/// A call that held this long starts again from the shortest pause.
const STEADY: Duration = Duration::from_secs(60);
const TICK: Duration = Duration::from_secs(5);
/// Every third tick, as often as a client says that it is still in a call.
const BEAT_EVERY: u32 = 3;
/// A bridge that has not even answered a ping for this long is gone.
const SILENCE: Duration = Duration::from_secs(15);
/// Discord's code for a bot that somebody took out of a call.
const DISCONNECTED: u16 = 4014;

#[derive(Deserialize)]
struct Notice {
    op: String,
    #[serde(default)]
    identity: String,
    #[serde(default)]
    why: String,
    /// Whether an ended call only broke, so that it is worth setting up anew.
    #[serde(default)]
    again: bool,
}

/// How a call's connection to the bridge ended.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Outcome {
    Over,
    Broke,
}

pub(super) async fn connect(
    settings: &BridgeSettings,
    route: &str,
    token: Option<&str>,
) -> anyhow::Result<Socket> {
    let mut request = settings.at(route).into_client_request()?;
    let headers = request.headers_mut();
    let secret = format!("Bearer {}", settings.secret);
    headers.insert("authorization", secret.parse()?);
    if let Some(token) = token {
        headers.insert("x-voice-token", token.parse()?);
    }
    let dialed = tokio::time::timeout(CONNECT_TIME, ws_client::connect_async(request));
    Ok(dialed.await??.0)
}

/// Keeps one call going until the bot, the bridge or its right to be there is gone.
pub(super) async fn follow(discord: Discord, native: Native, call: Arc<Call>, mut start: Value) {
    let mut following = Following {
        discord,
        native,
        call,
        told: (false, false),
        shown: Some(false),
        chores: JoinSet::new(),
        beating: false,
        showing: false,
        joined: false,
        restarted: false,
    };
    let mut tries = 0;
    loop {
        let began = Instant::now();
        let outcome = following.run(&mut start).await.unwrap_or_else(|error| {
            tracing::warn!(%error, "a call's connection to the voice bridge failed");
            Outcome::Broke
        });
        if began.elapsed() > STEADY {
            tries = 0;
        }
        let Some(wait) = PAUSES.get(tries).filter(|_| outcome == Outcome::Broke) else {
            break;
        };
        tries += 1;
        if !following.restart(&mut start, *wait).await {
            break;
        }
    }
    following.finish().await;
}

/// A chore that is done.
enum Done {
    /// Whether the bot may still be in the call.
    Beat(bool),
    /// What the others see now of whether the bot is deafened, or `None` when that failed.
    Shown(Option<bool>),
}

struct Following {
    discord: Discord,
    /// Free of charge: this is the server's own bookkeeping.
    native: Native,
    call: Arc<Call>,
    /// Speaking and deaf, as the bridge last heard it.
    told: (bool, bool),
    /// Whether the others in the call see the bot as deafened; `None` while that is not certain.
    shown: Option<bool>,
    /// What waits for the media server, which must not hold up the news of a right that went.
    chores: JoinSet<Done>,
    beating: bool,
    showing: bool,
    /// Whether the media server let the bot in.
    joined: bool,
    /// Whether the bot has yet to hear that its voice connection is a new one.
    restarted: bool,
}

impl Following {
    async fn run(&mut self, start: &mut Value) -> anyhow::Result<Outcome> {
        // Before the rights are read, so that no change falls in between.
        let mut events = self.discord.app.hub.subscribe();
        self.stop_chores().await;
        // A new participant is seen as listening until this server says otherwise.
        self.shown = Some(false);
        let mut leaving = self.call.leaving.subscribe();
        let Some(settings) = self.discord.app.voice.bridge().cloned() else {
            return Ok(Outcome::Over);
        };
        let Some(rights) = self.rights().await else {
            return Ok(Outcome::Over);
        };
        self.told = rights;
        (start["speak"], start["deaf"]) = (json!(rights.0), json!(rights.1));
        let mut socket = connect(&settings, "/v1/call", None).await?;
        say(&mut socket, start).await?;
        let mut tick = tokio::time::interval(TICK);
        let mut ticks = 0;
        let mut heard = Instant::now();
        loop {
            tokio::select! {
                moved = moved(&mut leaving) => return end(&mut socket, moved).await,
                frame = socket.next() => {
                    heard = Instant::now();
                    match frame {
                        Some(Ok(Message::Text(text))) => {
                            if let Some(outcome) = self.noted(&mut socket, text.as_str()).await? {
                                return Ok(outcome);
                            }
                        }
                        Some(Ok(Message::Close(_)) | Err(_)) | None => return Ok(Outcome::Broke),
                        Some(Ok(_)) => {}
                    }
                }
                event = events.recv() => {
                    let Some(concerns) = moves_rights(&event) else {
                        return Ok(Outcome::Over);
                    };
                    if concerns && !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                }
                () = self.call.changed.notified() => {
                    if !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                    self.show_deafened();
                }
                Some(done) = self.chores.join_next() => {
                    if !self.finished(done?) || !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                }
                _ = tick.tick() => {
                    anyhow::ensure!(heard.elapsed() < SILENCE, "the bridge fell silent");
                    socket.send(Message::Ping(Vec::new().into())).await?;
                    ticks += 1;
                    // A bot without any session cannot be told to leave, and its token may be gone.
                    let has_session = self.discord.sessions.any_of(self.call.bot);
                    if !has_session || !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                    if ticks_beat(ticks) {
                        self.beat();
                    }
                    self.show_deafened();
                }
            }
        }
    }

    /// Prepares a call that broke for another attempt. False when there is to be none.
    async fn restart(&mut self, start: &mut Value, wait: Duration) -> bool {
        let was_up = self.call.phase.send_replace(Phase::Starting) == Phase::Up;
        self.joined = false;
        self.stop_chores().await;
        if was_up {
            self.restarted = true;
            self.call.change_token();
        }
        let mut leaving = self.call.leaving.subscribe();
        if tokio::time::timeout(wait, moved(&mut leaving))
            .await
            .is_ok()
        {
            return false;
        }
        let path = format!("/channels/{}/voice/token", self.call.channel);
        match self.native.post::<Ticket>(&path, &json!({})).await {
            Ok(ticket) => start["livekit_token"] = json!(ticket.token),
            Err(refusal) if refusal.status.is_client_error() => return false,
            // The next attempt fails as well, and is followed by a longer pause.
            Err(refusal) => tracing::warn!(%refusal, "no new ticket for a bot's call"),
        }
        start["token"] = json!(self.call.token());
        true
    }

    /// Acts on what the bridge said. Returns how the call ended when it did.
    async fn noted(&mut self, socket: &mut Socket, text: &str) -> anyhow::Result<Option<Outcome>> {
        let notice: Notice = serde_json::from_str(text)?;
        match notice.op.as_str() {
            "waiting" => {
                self.call.phase.send_replace(Phase::Up);
                if std::mem::take(&mut self.restarted) {
                    let sessions = &self.discord.sessions;
                    let token = self.call.token();
                    sessions.call_restarted(self.call.bot, &token).await;
                }
            }
            "joined" => {
                self.joined = true;
                self.beat();
                self.show_deafened();
            }
            "who" => {
                let user = self.number_of(&notice.identity).await?;
                let person = json!({"op": "person", "identity": notice.identity, "user": user});
                say(socket, &person).await?;
            }
            "ended" => {
                tracing::info!(bot = %self.call.bot, channel = %self.call.channel, why = %notice.why, "a bot's call ended");
                let outcome = if notice.again {
                    Outcome::Broke
                } else {
                    Outcome::Over
                };
                return Ok(Some(outcome));
            }
            _ => {}
        }
        Ok(None)
    }

    /// Empty for somebody this server does not know, whom the bot then never hears of.
    async fn number_of(&self, identity: &str) -> anyhow::Result<String> {
        let store = &self.discord.app.store;
        let Ok(id) = Uuid::parse_str(identity) else {
            return Ok(String::new());
        };
        if !store.is_member(UserId(id)).await? {
            return Ok(String::new());
        }
        Ok(Ids(store).user(UserId(id)).await?.to_string())
    }

    /// Speaking and deaf, from the native checks and from what the bot said of itself. `None`
    /// when it may not be in the call.
    async fn rights(&self) -> Option<(bool, bool)> {
        let standing =
            crate::http::call_standing(&self.discord.app, self.call.bot, self.call.channel);
        let standing = standing.await;
        // Read after the wait, so that what the bot said meanwhile counts.
        rights_from(standing, self.call.own_state(), self.shown)
    }

    /// Tells the bridge when the rights changed. False when the bot has to leave.
    async fn renew(&mut self, socket: &mut Socket) -> anyhow::Result<bool> {
        let Some(rights) = self.rights().await else {
            return Ok(false);
        };
        if rights != self.told {
            self.told = rights;
            let rights = json!({"op": "rights", "speak": rights.0, "deaf": rights.1});
            say(socket, &rights).await?;
        }
        Ok(true)
    }

    /// Says that the bot is still there, as a client does.
    fn beat(&mut self) {
        if !self.joined || self.beating {
            return;
        }
        self.beating = true;
        let native = self.native.clone();
        let path = format!("/channels/{}/voice/heartbeat", self.call.channel);
        self.chores.spawn(crate::blocking::boxed(async move {
            Done::Beat(
                match native.done(Method::POST, &path, None::<&Value>).await {
                    Ok(()) => true,
                    Err(refusal) => !refusal.status.is_client_error(),
                },
            )
        }));
    }

    /// Shows the others in the call whether the bot listens, when they do not see it yet.
    fn show_deafened(&mut self) {
        let deafened = self.call.own_state().1;
        if !self.joined || self.showing || self.shown == Some(deafened) {
            return;
        }
        self.showing = true;
        // From here on until the answer, nobody knows which of the two they see.
        self.shown = None;
        let native = self.native.clone();
        let path = format!("/channels/{}/voice/deafened", self.call.channel);
        self.chores.spawn(crate::blocking::boxed(async move {
            let body = json!({"deafened": deafened});
            Done::Shown(match native.done(Method::PUT, &path, Some(&body)).await {
                Ok(()) => Some(deafened),
                Err(refusal) => {
                    tracing::warn!(%refusal, deafened, "a bot's deafened state was not shown; it stays deaf until it is");
                    None
                }
            })
        }));
    }

    /// Notes a chore that is done. False when the bot has to leave.
    fn finished(&mut self, done: Done) -> bool {
        match done {
            Done::Beat(may_stay) => {
                self.beating = false;
                return may_stay;
            }
            Done::Shown(shown) => {
                self.showing = false;
                self.shown = shown;
                // The bot may have changed its mind meanwhile. A failure waits for the next tick.
                if shown.is_some() {
                    self.show_deafened();
                }
            }
        }
        true
    }

    /// Nothing that was begun for one stay in a call may come through after it.
    async fn stop_chores(&mut self) {
        self.chores.shutdown().await;
        (self.beating, self.showing) = (false, false);
    }

    async fn finish(mut self) {
        self.stop_chores().await;
        self.call.phase.send_replace(Phase::Over);
        let was_current = self.discord.calls.forget(&self.call);
        let path = format!("/channels/{}/voice/heartbeat", self.call.channel);
        if let Err(refusal) = self
            .native
            .done(Method::DELETE, &path, None::<&Value>)
            .await
        {
            tracing::debug!(%refusal, "a bot's call was not cleared up");
        }
        if was_current {
            self.discord.sessions.call_ended(self.call.bot).await;
        }
    }
}

/// Whether an event may change what a bot may do; `None` when there are to be no more. Events that
/// were missed may have been about that.
fn moves_rights(event: &Result<Event, RecvError>) -> Option<bool> {
    match event {
        Ok(event) => Some(moves_permissions(event)),
        Err(RecvError::Lagged(_)) => Some(true),
        Err(RecvError::Closed) => None,
    }
}

/// Speaking and deaf. A right that cannot be read is no right, and nobody is listened to by a bot
/// that they see as deafened, or may see as that.
fn rights_from(
    standing: anyhow::Result<Option<Grants>>,
    (muted, deafened): (bool, bool),
    shown: Option<bool>,
) -> Option<(bool, bool)> {
    match standing {
        Ok(Some(grants)) => Some((
            grants.publish && !muted,
            !grants.subscribe || deafened || shown != Some(false),
        )),
        Ok(None) => None,
        Err(error) => {
            tracing::warn!(%error, "could not read what a bot may do in a call");
            Some((false, true))
        }
    }
}

/// Waits for the bot to leave. True when it went to another call.
async fn moved(leaving: &mut watch::Receiver<Option<Leaving>>) -> bool {
    let how = leaving.wait_for(Option::is_some).await;
    how.is_ok_and(|how| *how == Some(Leaving::Moved))
}

fn ticks_beat(ticks: u32) -> bool {
    ticks.is_multiple_of(BEAT_EVERY)
}

async fn say(socket: &mut Socket, message: &Value) -> anyhow::Result<()> {
    let sent = socket.send(Message::text(message.to_string()));
    tokio::time::timeout(CONNECT_TIME, sent).await??;
    Ok(())
}

async fn end(socket: &mut Socket, linger: bool) -> anyhow::Result<Outcome> {
    say(
        socket,
        &json!({"op": "end", "code": DISCONNECTED, "linger": linger}),
    )
    .await?;
    Ok(Outcome::Over)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn grants(publish: bool, subscribe: bool) -> anyhow::Result<Option<Grants>> {
        Ok(Some(Grants {
            subscribe,
            publish,
            publish_data: false,
        }))
    }

    #[test]
    fn a_right_that_cannot_be_read_is_none() {
        let unreadable = Err(anyhow::anyhow!("the database is locked"));
        let rights = rights_from(unreadable, (false, false), Some(false));
        assert_eq!(rights, Some((false, true)), "silent and deaf, not gone");
        assert_eq!(rights_from(Ok(None), (false, false), Some(false)), None);
    }

    #[test]
    fn a_bot_hears_only_what_it_may_and_is_seen_to() {
        let rights = |publish, subscribe, own, shown| {
            rights_from(grants(publish, subscribe), own, shown).unwrap()
        };
        let (off, seen) = ((false, false), Some(false));
        assert_eq!(rights(true, true, off, seen), (true, false));
        assert_eq!(rights(false, true, off, seen), (false, false));
        assert_eq!(rights(true, false, off, seen), (true, true));
        assert_eq!(rights(true, true, (true, true), seen), (false, true));
        assert_eq!(rights(true, true, off, Some(true)), (true, true));
        assert_eq!(rights(true, true, off, None), (true, true));
    }

    #[test]
    fn missed_events_count_as_a_change() {
        assert_eq!(moves_rights(&Err(RecvError::Lagged(1))), Some(true));
        assert_eq!(moves_rights(&Err(RecvError::Closed)), None);
    }
}
