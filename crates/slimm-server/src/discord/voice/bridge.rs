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
use tokio::time::Instant;
use uuid::Uuid;
use ws_client::tungstenite::Message;
use ws_client::tungstenite::client::IntoClientRequest;
use ws_client::{MaybeTlsStream, WebSocketStream};

use super::{Call, Leaving, Phase};
use crate::config::BridgeSettings;
use crate::discord::Discord;
use crate::discord::ids::Ids;
use crate::discord::native::Native;
use crate::hub::moves_permissions;
use crate::ids::UserId;

pub(super) type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

const CONNECT_TIME: Duration = Duration::from_secs(5);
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
pub(super) async fn follow(discord: Discord, native: Native, call: Arc<Call>, start: Value) {
    let mut following = Following {
        discord,
        native,
        call,
        told: (false, false),
        joined: false,
    };
    if let Err(error) = following.run(start).await {
        tracing::warn!(%error, "a call's connection to the voice bridge failed");
    }
    following.finish().await;
}

struct Following {
    discord: Discord,
    /// Free of charge: this is the server's own bookkeeping.
    native: Native,
    call: Arc<Call>,
    /// Speaking and deaf, as the bridge last heard it.
    told: (bool, bool),
    /// Whether the media server let the bot in.
    joined: bool,
}

impl Following {
    async fn run(&mut self, mut start: Value) -> anyhow::Result<()> {
        // Before the rights are read, so that no change falls in between.
        let mut events = self.discord.app.hub.subscribe();
        let mut leaving = self.call.leaving.subscribe();
        let Some(settings) = self.discord.app.voice.bridge().cloned() else {
            return Ok(());
        };
        let Some(rights) = self.rights().await else {
            return Ok(());
        };
        self.told = rights;
        (start["speak"], start["deaf"]) = (json!(rights.0), json!(rights.1));
        let mut socket = connect(&settings, "/v1/call", None).await?;
        say(&mut socket, &start).await?;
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
                            if !self.noted(&mut socket, text.as_str()).await? {
                                return Ok(());
                            }
                        }
                        Some(Ok(Message::Close(_)) | Err(_)) | None => return Ok(()),
                        Some(Ok(_)) => {}
                    }
                }
                event = events.recv() => {
                    let concerns = match event {
                        Ok(event) => moves_permissions(&event),
                        Err(RecvError::Lagged(_)) => true,
                        Err(RecvError::Closed) => return Ok(()),
                    };
                    if concerns && !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                }
                () = self.call.changed.notified() => {
                    if !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                    self.show_deafened().await;
                }
                _ = tick.tick() => {
                    anyhow::ensure!(heard.elapsed() < SILENCE, "the bridge fell silent");
                    socket.send(Message::Ping(Vec::new().into())).await?;
                    ticks += 1;
                    // A bot without any session cannot be told to leave, and its token may be gone.
                    let has_session = self.discord.sessions.any_of(self.call.bot);
                    let beaten = !ticks_beat(ticks) || self.beat().await;
                    if !has_session || !beaten || !self.renew(&mut socket).await? {
                        return end(&mut socket, false).await;
                    }
                }
            }
        }
    }

    /// Acts on what the bridge said. False when the call is over.
    async fn noted(&mut self, socket: &mut Socket, text: &str) -> anyhow::Result<bool> {
        let notice: Notice = serde_json::from_str(text)?;
        match notice.op.as_str() {
            "waiting" => {
                self.call.phase.send_replace(Phase::Up);
            }
            "joined" => {
                self.joined = true;
                if !self.beat().await {
                    end(socket, false).await?;
                    return Ok(false);
                }
                self.show_deafened().await;
            }
            "who" => {
                let user = self.number_of(&notice.identity).await?;
                let person = json!({"op": "person", "identity": notice.identity, "user": user});
                say(socket, &person).await?;
            }
            "ended" => {
                tracing::info!(bot = %self.call.bot, channel = %self.call.channel, why = %notice.why, "a bot's call ended");
                return Ok(false);
            }
            _ => {}
        }
        Ok(true)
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
        let (muted, deafened) = self.call.own_state();
        let standing =
            crate::http::call_standing(&self.discord.app, self.call.bot, self.call.channel);
        match standing.await {
            Ok(Some(grants)) => Some((grants.publish && !muted, !grants.subscribe || deafened)),
            Ok(None) => None,
            Err(error) => {
                tracing::warn!(%error, "could not read what a bot may do in a call");
                Some((false, true))
            }
        }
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

    /// Says that the bot is still there, as a client does. False when it may not be any more.
    async fn beat(&self) -> bool {
        if !self.joined {
            return true;
        }
        let path = format!("/channels/{}/voice/heartbeat", self.call.channel);
        match self.native.done(Method::POST, &path, None::<&Value>).await {
            Ok(()) => true,
            Err(refusal) => !refusal.status.is_client_error(),
        }
    }

    /// Shows the others in the call whether the bot listens.
    async fn show_deafened(&self) {
        if !self.joined {
            return;
        }
        let path = format!("/channels/{}/voice/deafened", self.call.channel);
        let body = json!({"deafened": self.call.own_state().1});
        if let Err(refusal) = self.native.done(Method::PUT, &path, Some(&body)).await {
            tracing::debug!(%refusal, "a bot's deafened state was not shown");
        }
    }

    async fn finish(self) {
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

async fn end(socket: &mut Socket, linger: bool) -> anyhow::Result<()> {
    say(
        socket,
        &json!({"op": "end", "code": DISCONNECTED, "linger": linger}),
    )
    .await
}
