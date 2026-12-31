// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One connection: the handshake, heartbeats, and frames out of a session.

use std::time::Duration;

use axum::extract::ws::{CloseFrame, Message, WebSocket};
use futures_util::{SinkExt, StreamExt, stream::SplitSink, stream::SplitStream};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use slimm_discord::gateway::{
    Close, Frame, Identify, RequestMembers, Resume, intent, op, valid_intents,
};
use tokio::sync::{mpsc, oneshot};
use tokio::time::Instant;
use uuid::Uuid;

use super::encoding::{Encoding, Said};
use super::line::{Out, line};
use super::packing::{Packed, Packing};
use super::registry::NotNow;
use super::session::{Heard, Order, Session, Terms};
use super::{presence, ready};
use crate::discord::Discord;
use crate::discord::ids::Ids;
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::http::in_process::Meter;
use crate::http::ws::bridge::Online;
use crate::hub::PendingGuard;
use crate::ratelimit::Class;
use crate::serve::MaybeStopping;
use crate::store::SessionContext;

/// Discord's own, and well inside the time after which a silent connection is dropped.
const HEARTBEAT_MS: u64 = 41_250;
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);
/// Frames a bot may send a minute, as on Discord.
const FRAMES_A_MINUTE: u32 = 120;
/// Between the opening event and the server. Some bots listen only once they know that they are
/// signed in, and on Discord the server comes a few milliseconds later.
const BREATH: Duration = Duration::from_millis(20);
/// How many members make the opening event leave the rest to be asked for.
const LARGE: u64 = 50;

/// What the connection was opened with.
pub(super) struct Opening {
    pub(super) version: u8,
    pub(super) encoding: Option<String>,
    pub(super) packing: Option<String>,
    pub(super) origin: Origin,
    pub(super) address: String,
}

/// Why a connection ends: with a code for the bot, or because it is gone already.
enum End {
    Code(Close),
    Restart,
    Gone,
    /// The bot said that it will not come back to its session.
    Left,
}

type Step<T> = Result<T, End>;

struct Wire {
    sink: SplitSink<WebSocket, Message>,
    stream: SplitStream<WebSocket>,
    encoding: Encoding,
    packing: Packing,
    /// The start of the current minute and the frames seen in it.
    minute: (Instant, u32),
}

/// An identified connection.
struct Attached {
    discord: Discord,
    ctx: SessionContext,
    native: Native,
    orders: mpsc::Sender<Order>,
    out: mpsc::Receiver<Out>,
    /// Whether the opening event is still to be sent.
    is_opening: bool,
    _online: Online,
}

pub(super) async fn serve(
    socket: WebSocket,
    discord: Discord,
    opening: Opening,
    (pending, stopping): (PendingGuard, MaybeStopping),
) {
    let (sink, stream) = socket.split();
    let packing = Packing::named(opening.packing.as_deref());
    let encoding = Encoding::named(opening.encoding.as_deref());
    let refused = match (&packing, opening.version) {
        (_, version) if !(6..=10).contains(&version) => Some(Close::InvalidApiVersion),
        (None, _) => Some(Close::DecodeError),
        _ if encoding.is_none() => Some(Close::DecodeError),
        _ => None,
    };
    let mut wire = Wire {
        sink,
        stream,
        encoding: encoding.unwrap_or(Encoding::Json),
        packing: packing.unwrap_or(Packing::Plain),
        minute: (Instant::now(), 0),
    };
    let end = match refused {
        Some(code) => End::Code(code),
        None => match converse(&mut wire, discord, opening, (pending, stopping)).await {
            Ok(()) => End::Gone,
            Err(end) => end,
        },
    };
    wire.finish(end).await;
}

/// With a trace like Discord's. A library in Clojure reads a packed frame until it has as many
/// bytes as came in, so one that packing makes longer stops it for good.
fn hello() -> Value {
    let trace = r#"["slim-m",{"micros":0.0}]"#;
    json!({"heartbeat_interval": HEARTBEAT_MS, "_trace": [trace]})
}

async fn converse(
    wire: &mut Wire,
    discord: Discord,
    opening: Opening,
    (pending, mut stopping): (PendingGuard, MaybeStopping),
) -> Step<()> {
    wire.control(op::HELLO, hello()).await?;
    let deadline = Instant::now() + discord.app.hub.bot_auth_deadline();
    let mut attached = loop {
        let next = tokio::select! {
            next = tokio::time::timeout_at(deadline, wire.next()) => next,
            () = stopping.begun() => return Err(End::Restart),
        };
        let Ok(next) = next else {
            let limiter = &discord.app.limiter;
            limiter.check(Class::HelloFailure, &opening.address);
            return Err(End::Code(Close::SessionTimedOut));
        };
        let frame = next?;
        match frame.op {
            op::HEARTBEAT => wire.control(op::HEARTBEAT_ACK, Value::Null).await?,
            op::IDENTIFY => match identify(&discord, &opening, read(frame.d)?).await? {
                Some(attached) => break attached,
                None => wire.control(op::INVALID_SESSION, json!(false)).await?,
            },
            op::RESUME => match resume(&discord, &opening, read(frame.d)?).await? {
                Some(attached) => break attached,
                None => wire.control(op::INVALID_SESSION, json!(false)).await?,
            },
            _ => return Err(End::Code(Close::NotAuthenticated)),
        }
    };
    drop(pending);
    let done = pump(wire, &mut attached, &mut stopping).await;
    if let Err(End::Left) = done {
        attached.out.close();
        let _ = attached.orders.send(Order::EndIfAlone).await;
    }
    done
}

/// Both directions until one side ends. As on Discord, only the bot's heartbeats say that it
/// is alive: a library with a WebSocket reader of its own may not know what a ping is.
async fn pump(wire: &mut Wire, attached: &mut Attached, stopping: &mut MaybeStopping) -> Step<()> {
    let liveness = attached.discord.app.hub.liveness_deadline();
    let mut heard = Instant::now();
    loop {
        tokio::select! {
            out = attached.out.recv() => match out {
                Some(Out::Frame(frame)) => {
                    wire.text(&frame.text).await?;
                    if std::mem::take(&mut attached.is_opening) {
                        tokio::time::sleep(BREATH).await;
                    }
                }
                Some(Out::Reached(asked)) => {
                    let _ = asked.send(());
                }
                Some(Out::Close(code)) => return Err(End::Code(code)),
                Some(Out::Restart) => return Err(End::Restart),
                // The session let go of this connection because it did not keep up.
                None => return Err(End::Restart),
            },
            frame = wire.next() => {
                heard = Instant::now();
                incoming(wire, attached, frame?).await?;
            }
            // Without a goodbye a bot waits for its heartbeats to go unanswered.
            () = stopping.begun() => return Err(End::Restart),
            () = tokio::time::sleep_until(heard + liveness) => {
                return Err(End::Code(Close::SessionTimedOut));
            }
        }
    }
}

async fn incoming(wire: &mut Wire, attached: &Attached, frame: Frame) -> Step<()> {
    match frame.op {
        op::HEARTBEAT => {
            attached
                .discord
                .app
                .hub
                .presence()
                .touch(attached.ctx.user_id);
            if let Some(seq) = frame.d.as_u64() {
                let _ = attached.orders.try_send(Order::Seen(seq));
            }
            wire.control(op::HEARTBEAT_ACK, Value::Null).await
        }
        op::PRESENCE_UPDATE => {
            presence::apply(&attached.discord, &attached.native, &frame.d).await;
            Ok(())
        }
        op::REQUEST_GUILD_MEMBERS => {
            let wanted: RequestMembers = read(frame.d)?;
            let sent = attached.orders.send(Order::Members(Box::new(wanted))).await;
            sent.map_err(|_| End::Restart)
        }
        op::VOICE_STATE_UPDATE => {
            let sent = attached.orders.send(Order::Voice(read(frame.d)?)).await;
            sent.map_err(|_| End::Restart)
        }
        // Neither is answered here, and asking must not cost a bot its connection.
        op::REQUEST_SOUNDBOARD_SOUNDS | op::REQUEST_CHANNEL_INFO => Ok(()),
        op::IDENTIFY | op::RESUME => Err(End::Code(Close::AlreadyAuthenticated)),
        _ => Err(End::Code(Close::UnknownOpcode)),
    }
}

fn read<T: DeserializeOwned>(data: Value) -> Step<T> {
    serde_json::from_value(data).map_err(|_| End::Code(Close::DecodeError))
}

/// Signs a bot in and takes the places its connection needs.
async fn admit(
    discord: &Discord,
    opening: &Opening,
    token: &str,
) -> Step<(SessionContext, Native, Online)> {
    let token = token.strip_prefix("Bot ").unwrap_or(token).trim();
    let found = discord.sign_in(token).await;
    let found = found.map_err(|_| End::Code(Close::UnknownError))?;
    let Some(ctx) = found else {
        discord
            .app
            .limiter
            .check(Class::HelloFailure, &opening.address);
        return Err(End::Code(Close::AuthenticationFailed));
    };
    let online = Online::claim(&discord.app, &ctx).await;
    let online = online.ok_or(End::Code(Close::RateLimited))?;
    let meter = std::sync::Arc::new(Meter::default());
    let native = Native::new(discord.native.clone(), ctx.clone(), meter);
    Ok((ctx, native, online))
}

/// `None` when the bot starts too often and has to wait a little.
async fn identify(discord: &Discord, opening: &Opening, asked: Identify) -> Step<Option<Attached>> {
    // Before anything is read, so that nothing falls between the picture and the events.
    let heard = Heard {
        durable: discord.app.hub.subscribe(),
        fleeting: discord.app.hub.subscribe_ephemeral(),
        numbers: discord.app.hub.watch_numbers(),
    };
    let (ctx, native, online) = admit(discord, opening, &asked.token).await?;
    match discord
        .sessions
        .start(ctx.user_id, std::time::Instant::now())
    {
        Ok(()) => {}
        Err(NotNow::Soon) => return Ok(None),
        Err(NotNow::Spent) => return Err(End::Code(Close::RateLimited)),
    }
    let mut intents = asked.intents.unwrap_or(0);
    if !valid_intents(intents) {
        return Err(End::Code(Close::InvalidIntents));
    }
    // Before version 10 a bot had the text of messages without saying that it wants it.
    if opening.version < 10 {
        intents |= intent::MESSAGE_CONTENT;
    }
    let shard = asked.shard.unwrap_or([0, 1]);
    if shard[0] >= shard[1] {
        return Err(End::Code(Close::InvalidShard));
    }
    let broken = |error: anyhow::Error| {
        tracing::warn!(%error, "a bot could not be let in");
        End::Code(Close::UnknownError)
    };
    let guild = Ids(&discord.app.store).guild().await.map_err(broken)?;
    let large = asked.large_threshold.unwrap_or(LARGE).clamp(50, 250);
    let terms = Terms {
        id: Uuid::now_v7().simple().to_string(),
        intents,
        has_guild: (guild.0 >> 22) % u64::from(shard[1]) == u64::from(shard[0]),
        has_dms: shard[0] == 0,
        large: usize::try_from(large).unwrap_or(usize::MAX),
        origin: opening.origin.clone(),
    };
    if let Some(wanted) = &asked.presence {
        presence::apply(discord, &native, wanted).await;
    }
    let id = terms.id.clone();
    let mut session = Session::new((discord.clone(), native.clone()), terms, heard);
    ready::open(&mut session, shard).await.map_err(broken)?;

    let (orders, inbox) = mpsc::channel(16);
    // First of all: a twin that starts at the same moment ends a session without a connection.
    let waiting = ask_for_line(&orders, None).await.ok_or(End::Restart)?;
    let ended = discord
        .sessions
        .add(id.clone(), (ctx.user_id, shard), orders.clone());
    for ended in ended.ok_or(End::Code(Close::RateLimited))? {
        let _ = ended.try_send(Order::End);
    }
    for twin in discord.sessions.twins(&id) {
        let _ = twin.try_send(Order::EndIfAlone);
    }
    crate::sleep::work::spawn("bots", session.run(inbox));
    let out = waiting.answered().await.ok_or(End::Restart)?;
    Ok(Some(Attached {
        discord: discord.clone(),
        ctx,
        native,
        orders,
        out,
        is_opening: true,
        _online: online,
    }))
}

/// `None` when there is nothing to go back to and the bot has to identify again.
async fn resume(discord: &Discord, opening: &Opening, asked: Resume) -> Step<Option<Attached>> {
    let (ctx, native, online) = admit(discord, opening, &asked.token).await?;
    let seen = asked.seq.unwrap_or(0);
    let found = match discord.sessions.find(&asked.session_id, ctx.user_id) {
        Some(orders) => attach(&orders, Some(seen)).await.map(|out| (orders, out)),
        None => None,
    };
    let Some((orders, out)) = found else {
        // What the bot says it has must not reach it again once it identifies.
        let leftovers = &discord.sessions.leftovers;
        leftovers.had_before_end(ctx.user_id, &asked.session_id, seen);
        return Ok(None);
    };
    Ok(Some(Attached {
        discord: discord.clone(),
        ctx,
        native,
        orders,
        out,
        is_opening: false,
        _online: online,
    }))
}

/// A connection that asked a session for its events.
struct Asked {
    from: mpsc::Receiver<Out>,
    kept: oneshot::Receiver<bool>,
}

impl Asked {
    async fn answered(self) -> Option<mpsc::Receiver<Out>> {
        self.kept.await.ok()?.then_some(self.from)
    }
}

async fn ask_for_line(orders: &mpsc::Sender<Order>, seen: Option<u64>) -> Option<Asked> {
    let (out, from) = line();
    let (reply, kept) = oneshot::channel();
    orders.send(Order::Attach { out, seen, reply }).await.ok()?;
    Some(Asked { from, kept })
}

async fn attach(orders: &mpsc::Sender<Order>, seen: Option<u64>) -> Option<mpsc::Receiver<Out>> {
    ask_for_line(orders, seen).await?.answered().await
}

impl Wire {
    async fn message(&mut self, message: Message) -> Step<()> {
        let sent = tokio::time::timeout(WRITE_TIMEOUT, self.sink.send(message)).await;
        match sent {
            Ok(Ok(())) => Ok(()),
            _ => Err(End::Gone),
        }
    }

    async fn text(&mut self, frame: &str) -> Step<()> {
        let broken = |_| End::Code(Close::UnknownError);
        let written = self.encoding.write(frame).map_err(broken)?;
        let packed = self.packing.pack(written);
        let packed = packed.map_err(|_| End::Code(Close::UnknownError))?;
        self.message(match packed {
            Packed::Text(text) => Message::Text(text.into()),
            Packed::Binary(bytes) => Message::Binary(bytes.into()),
        })
        .await
    }

    async fn send(&mut self, frame: &Frame) -> Step<()> {
        let text = serde_json::to_string(frame).map_err(|_| End::Code(Close::UnknownError))?;
        self.text(&text).await
    }

    async fn control(&mut self, op: u8, data: Value) -> Step<()> {
        self.send(&Frame::control(op, data)).await
    }

    /// The next frame that says something. Pings are answered below this.
    async fn next(&mut self) -> Step<Frame> {
        loop {
            let said = match self.stream.next().await {
                Some(Ok(Message::Text(text))) => Said::Text(text),
                Some(Ok(Message::Binary(bytes))) => Said::Binary(bytes),
                Some(Ok(Message::Ping(_) | Message::Pong(_))) => continue,
                // As on Discord: with any other code the bot may still resume.
                Some(Ok(Message::Close(Some(said)))) if matches!(said.code, 1000 | 1001) => {
                    return Err(End::Left);
                }
                Some(Ok(Message::Close(_)) | Err(_)) | None => return Err(End::Gone),
            };
            if self.minute.0.elapsed() > Duration::from_secs(60) {
                self.minute = (Instant::now(), 0);
            }
            self.minute.1 += 1;
            if self.minute.1 > FRAMES_A_MINUTE {
                return Err(End::Code(Close::RateLimited));
            }
            let frame = self.encoding.read(&said);
            return frame.ok_or(End::Code(Close::DecodeError));
        }
    }

    async fn finish(mut self, end: End) {
        let code = match end {
            End::Gone | End::Left => return,
            End::Code(code) => code,
            End::Restart => {
                let _ = self.control(op::RECONNECT, Value::Null).await;
                Close::UnknownError
            }
        };
        let close = CloseFrame {
            code: code as u16,
            reason: code.reason().into(),
        };
        let _ = self.message(Message::Close(Some(close))).await;
    }
}

#[cfg(test)]
mod tests {
    use super::super::encoding::Written;
    use super::*;

    #[test]
    fn no_control_frame_is_longer_packed_than_plain() {
        let mut packing = Packing::named(Some("zlib-stream")).unwrap();
        for (op, data) in [
            (op::HELLO, hello()),
            (op::HEARTBEAT_ACK, Value::Null),
            (op::HEARTBEAT_ACK, Value::Null),
            (op::INVALID_SESSION, json!(false)),
            (op::RECONNECT, Value::Null),
        ] {
            let text = serde_json::to_string(&Frame::control(op, data)).unwrap();
            let Packed::Binary(packed) = packing.pack(Written::Text(&text)).unwrap() else {
                panic!("not packed");
            };
            assert!(packed.len() <= text.len(), "{} for {text}", packed.len());
        }
    }
}
