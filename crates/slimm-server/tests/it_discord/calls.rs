// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot of its own in a call: what it is told, and what the voice bridge is told about it. The
//! bridge here is a stand-in that writes everything down; the real one has tests of its own.

use std::net::SocketAddr;
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use slimm_server::config::BridgeSettings;
use slimm_server::permissions::Permissions;
use slimm_server::voice::VoiceService;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::handshake::server::{ErrorResponse, Request, Response};
use tokio_tungstenite::tungstenite::protocol::CloseFrame;
use tokio_tungstenite::{WebSocketStream, connect_async};

use super::socket::{EVERYTHING, Live, listen};
use super::support::app::TestApp;
use super::support::fake_sfu::{RecordingRoomService, spawn_sfu};
use super::support::ws::Client;
use super::world::{PLAIN, World, number};

const SECRET: &str = "a-secret-at-least-32-chars-long!";
const VOICE_STATES: u64 = 1 << 7;
pub const SPEAKER: i64 = PLAIN | Permissions::CONNECT.bits() | Permissions::SPEAK.bits();

type Socket = WebSocketStream<TcpStream>;

/// One connection the server made to the bridge.
pub struct Dialed {
    pub path: String,
    token: String,
    socket: Socket,
}

impl Dialed {
    /// What the server says next. The time is for all of it, because its pings never stop.
    pub async fn next(&mut self) -> Value {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        loop {
            let frame = tokio::time::timeout_at(deadline, self.socket.next()).await;
            match frame.expect("the server says something").unwrap().unwrap() {
                Message::Text(text) => return serde_json::from_str(&text).unwrap(),
                Message::Close(_) => return Value::Null,
                _ => {}
            }
        }
    }

    pub async fn say(&mut self, message: Value) {
        self.socket
            .send(Message::Text(message.to_string()))
            .await
            .unwrap();
    }
}

async fn fake_bridge() -> (SocketAddr, mpsc::UnboundedReceiver<Dialed>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let (dialed, inbox) = mpsc::unbounded_channel();
    tokio::spawn(async move {
        while let Ok((tcp, _)) = listener.accept().await {
            let (mut path, mut token) = (String::new(), String::new());
            #[allow(clippy::result_large_err)]
            let read = |request: &Request, reply: Response| -> Result<Response, ErrorResponse> {
                let header = |name: &str| {
                    let value = request.headers().get(name);
                    value.map_or("", |v| v.to_str().unwrap()).to_owned()
                };
                assert_eq!(header("authorization"), format!("Bearer {SECRET}"));
                path = request.uri().path().to_owned();
                token = header("x-voice-token");
                Ok(reply)
            };
            let socket = tokio_tungstenite::accept_hdr_async(tcp, read)
                .await
                .unwrap();
            let _ = dialed.send(Dialed {
                path,
                token,
                socket,
            });
        }
    });
    (addr, inbox)
}

pub struct Stage {
    pub world: World,
    pub sfu: RecordingRoomService,
    pub addr: SocketAddr,
    pub live: Live,
    pub bridge: mpsc::UnboundedReceiver<Dialed>,
    pub lounge: String,
    games: String,
}

impl Stage {
    pub async fn start(name: &str, permissions: i64) -> Self {
        let (bridge_addr, bridge) = fake_bridge().await;
        let sfu = RecordingRoomService::default();
        let sfu_url = spawn_sfu(sfu.clone()).await;
        let voice =
            VoiceService::for_test(&sfu_url, "key", SECRET).with_bridge(Some(BridgeSettings {
                url: format!("ws://{bridge_addr}"),
                secret: SECRET.to_owned(),
                livekit_url: Some("ws://livekit:7880".to_owned()),
            }));
        let app = TestApp::start_with(&format!("discord-{name}"), |state| state.voice(voice)).await;
        let world = World::in_app(app, permissions).await;
        let mut channels = Vec::new();
        for name in ["lounge", "games"] {
            let body = json!({"name": name, "kind": "voice"});
            let made = world
                .native(&world.app.admin.token, "POST", "/channels", body)
                .await;
            channels.push(made["id"].as_str().unwrap().to_owned());
        }
        let [lounge, games] = channels.try_into().unwrap();
        // What everybody may do comes from the bot's own role alone in these tests.
        let addr = listen(&world).await;
        let mut live = Live::open(addr, "").await;
        live.identify(&world.bot, EVERYTHING | VOICE_STATES).await;
        live.next("GUILD_CREATE").await;
        Self {
            world,
            sfu,
            addr,
            live,
            bridge,
            lounge,
            games,
        }
    }

    pub async fn ask(&mut self, channel: Option<&str>, own: (bool, bool)) {
        let channel = channel.map(number);
        let data = json!({"guild_id": self.world.guild, "channel_id": channel,
            "self_mute": own.0, "self_deaf": own.1});
        self.live.send(json!({"op": 4, "d": data})).await;
    }

    pub async fn dialed(&mut self) -> Dialed {
        let next = tokio::time::timeout(Duration::from_secs(10), self.bridge.recv()).await;
        next.expect("the server calls the bridge").unwrap()
    }

    /// Joins and returns the voice token and the call's connection, past its start.
    pub async fn join(&mut self, channel: &str) -> (String, Dialed, Value) {
        self.ask(Some(channel), (false, false)).await;
        let state = self.live.next("VOICE_STATE_UPDATE").await;
        assert_eq!(state["channel_id"], json!(number(channel)));
        assert_eq!(state["user_id"], json!(self.world.bot_id));
        let server = self.live.next("VOICE_SERVER_UPDATE").await;
        assert_eq!(server["guild_id"], json!(self.world.guild));
        let endpoint = self.addr.to_string();
        assert_eq!(server["endpoint"], json!(endpoint));
        let mut call = self.dialed().await;
        assert_eq!(call.path, "/v1/call");
        let start = call.next().await;
        assert_eq!(start["op"], "start");
        assert_eq!(start["token"], server["token"]);
        assert_eq!(start["session"], state["session_id"]);
        assert_eq!(start["session"], json!(self.live.session));
        assert_eq!(start["livekit_url"], "ws://livekit:7880");
        call.say(json!({"op": "waiting"})).await;
        let token = server["token"].as_str().unwrap().to_owned();
        (token, call, start)
    }

    pub async fn voice(&self, first: Value) -> Client {
        self.voice_at("/gateway/voice?v=8", first).await
    }

    pub async fn voice_at(&self, path: &str, first: Value) -> Client {
        let address = format!("ws://{}{path}", self.addr);
        let (mut socket, _) = connect_async(address).await.unwrap();
        let hello = frame(&mut socket).await.unwrap();
        assert_eq!((&hello["op"], &hello["d"]["v"]), (&json!(8), &json!(8)));
        socket.send(Message::Text(first.to_string())).await.unwrap();
        socket
    }

    pub async fn deny(&self, channel: &str, permission: Permissions) {
        let bot = &self.world.bot_uuid;
        let path = format!("/channels/{channel}/overwrites/member/{bot}");
        let body = json!({"allow": 0, "deny": permission.bits()});
        let admin = &self.world.app.admin.token;
        self.world.native(admin, "PUT", &path, body).await;
    }
}

/// The next frame, or the code the connection was closed with.
pub async fn frame(socket: &mut Client) -> Result<Value, u16> {
    loop {
        let next = tokio::time::timeout(Duration::from_secs(10), socket.next()).await;
        match next.expect("a frame within ten seconds") {
            Some(Ok(Message::Text(text))) => return Ok(serde_json::from_str(&text).unwrap()),
            Some(Ok(Message::Close(Some(close)))) => return Err(close.code.into()),
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
            other => panic!("{other:?}"),
        }
    }
}

pub fn identify(token: &str) -> Value {
    json!({"op": 0, "d": {"server_id": "1", "user_id": "1", "session_id": "1", "token": token}})
}

#[tokio::test]
async fn a_bot_that_may_joins_and_talks_to_the_bridge() {
    let mut stage = Stage::start("calls-join", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (token, mut call, start) = stage.join(&lounge).await;
    assert_eq!(
        (&start["speak"], &start["deaf"]),
        (&json!(true), &json!(false))
    );

    let mut bot = stage.voice(identify(&token)).await;
    let mut pipe = stage.dialed().await;
    assert_eq!((pipe.path.as_str(), &pipe.token), ("/v1/voice", &token));
    assert_eq!(pipe.next().await, identify(&token));
    pipe.say(json!({"op": 2, "d": "ready"})).await;
    assert_eq!(frame(&mut bot).await.unwrap()["d"], "ready");

    let member = stage.world.app.member.id.to_string();
    call.say(json!({"op": "who", "identity": member})).await;
    let person = call.next().await;
    assert_eq!(person["user"], json!(stage.world.member_number()));
    let nobody = uuid::Uuid::now_v7().to_string();
    call.say(json!({"op": "who", "identity": nobody})).await;
    assert_eq!(call.next().await["user"], "");

    let close = CloseFrame {
        code: 4014.into(),
        reason: "Disconnected.".into(),
    };
    pipe.socket.close(Some(close)).await.unwrap();
    assert_eq!(frame(&mut bot).await, Err(4014));
}

#[tokio::test]
async fn a_bot_that_may_not_connect_is_told_nothing() {
    let mut stage = Stage::start("calls-refused", SPEAKER).await;
    let lounge = stage.lounge.clone();
    stage.deny(&lounge, Permissions::CONNECT).await;
    stage.ask(Some(&lounge), (false, false)).await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    let told = stage.live.until_quiet().await;
    assert!(
        !told.iter().any(|name| name.starts_with("VOICE")),
        "{told:?}"
    );
    assert!(stage.bridge.try_recv().is_err());
}

#[tokio::test]
async fn a_right_that_goes_is_gone_for_the_bridge_at_once() {
    let mut stage = Stage::start("calls-rights", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (_, mut call, _) = stage.join(&lounge).await;

    stage.deny(&lounge, Permissions::SPEAK).await;
    assert_eq!(
        call.next().await,
        json!({"op": "rights", "speak": false, "deaf": false})
    );
    stage.deny(&lounge, Permissions::NONE).await;
    assert_eq!(
        call.next().await,
        json!({"op": "rights", "speak": true, "deaf": false})
    );

    let silence = format!("/members/{}/voice-silence", stage.world.bot_uuid);
    let admin = stage.world.app.admin.token.clone();
    let muted = json!({"muted": true, "deafened": false});
    stage.world.native(&admin, "PUT", &silence, muted).await;
    assert_eq!(
        call.next().await,
        json!({"op": "rights", "speak": false, "deaf": false})
    );

    stage.deny(&lounge, Permissions::CONNECT).await;
    let end = call.next().await;
    assert_eq!((&end["op"], &end["code"]), (&json!("end"), &json!(4014)));
    loop {
        let state = stage.live.next("VOICE_STATE_UPDATE").await;
        if state["channel_id"].is_null() {
            break;
        }
    }
}

#[tokio::test]
async fn a_bot_mutes_itself_without_a_new_connection() {
    let mut stage = Stage::start("calls-self", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (_, mut call, _) = stage.join(&lounge).await;
    stage.ask(Some(&lounge), (true, true)).await;
    let state = stage.live.next("VOICE_STATE_UPDATE").await;
    assert_eq!(
        (&state["self_mute"], &state["self_deaf"]),
        (&json!(true), &json!(true))
    );
    assert_eq!(
        call.next().await,
        json!({"op": "rights", "speak": false, "deaf": true})
    );
}

/// A bot that starts anew has no voice connection, so it needs to hear where to open one.
#[tokio::test]
async fn a_new_session_that_joins_the_same_call_gets_a_connection_of_its_own() {
    let mut stage = Stage::start("calls-anew", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (first, _old, _) = stage.join(&lounge).await;
    let intents = EVERYTHING | VOICE_STATES;
    let mut anew = Live::open(stage.addr, "").await;
    anew.identify(&stage.world.bot, intents).await;
    anew.next("GUILD_CREATE").await;
    stage.live = anew;
    let (second, _new, _) = stage.join(&lounge).await;
    assert_ne!(first, second);
}

#[tokio::test]
async fn a_bot_goes_to_another_call_and_leaves_it() {
    let mut stage = Stage::start("calls-move", SPEAKER).await;
    let (lounge, games) = (stage.lounge.clone(), stage.games.clone());
    let (first, mut old, _) = stage.join(&lounge).await;
    let (second, mut new, _) = stage.join(&games).await;
    assert_ne!(first, second);
    assert_eq!(
        old.next().await,
        json!({"op": "end", "code": 4014, "linger": true})
    );
    let mut late = stage.voice(identify(&first)).await;
    assert_eq!(
        frame(&mut late).await,
        Err(4004),
        "the old call's token is spent"
    );

    stage.ask(None, (false, false)).await;
    assert!(stage.live.next("VOICE_STATE_UPDATE").await["channel_id"].is_null());
    assert_eq!(
        new.next().await,
        json!({"op": "end", "code": 4014, "linger": false})
    );
}

#[tokio::test]
async fn nobody_reaches_the_bridge_without_a_token() {
    let mut stage = Stage::start("calls-strangers", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (token, _call, _) = stage.join(&lounge).await;
    for (first, code) in [
        (identify("wrong"), 4004),
        (identify(""), 4004),
        (identify(&token[1..]), 4004),
        (json!({"op": 7, "d": {"token": "wrong"}}), 4006),
        (json!({"op": 1, "d": {"token": token}}), 4003),
        (json!("nonsense"), 4003),
    ] {
        let mut socket = stage.voice(first.clone()).await;
        assert_eq!(frame(&mut socket).await, Err(code), "{first}");
    }
    assert!(stage.bridge.try_recv().is_err());
}

#[tokio::test]
async fn a_call_that_the_bridge_ends_is_over_for_the_bot() {
    let mut stage = Stage::start("calls-gone", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (_, mut call, _) = stage.join(&lounge).await;
    call.say(json!({"op": "ended", "why": "removed by server"}))
        .await;
    assert!(stage.live.next("VOICE_STATE_UPDATE").await["channel_id"].is_null());
    let (_, _call, _) = stage.join(&lounge).await;
}

#[tokio::test]
async fn a_call_that_breaks_goes_on_behind_a_new_connection() {
    let mut stage = Stage::start("calls-broken", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (old, call, _) = stage.join(&lounge).await;
    drop(call);
    let mut call = stage.dialed().await;
    let start = call.next().await;
    assert_eq!(start["op"], "start");
    assert_ne!(start["token"], json!(old));
    call.say(json!({"op": "waiting"})).await;
    let server = stage.live.next("VOICE_SERVER_UPDATE").await;
    assert_eq!(server["token"], start["token"]);
    let mut refused = stage.voice(identify(&old)).await;
    assert_eq!(frame(&mut refused).await, Err(4004));
    // A bot that leaves while its call is broken is not brought back.
    drop(call);
    stage.ask(None, (false, false)).await;
    assert!(stage.live.next("VOICE_STATE_UPDATE").await["channel_id"].is_null());
    let (_, _call, _) = stage.join(&lounge).await;
}

/// The address is `host:port`. A program connects to it as it is, or keeps the older path.
/// discordgo names no version.
#[tokio::test]
async fn a_voice_connection_is_taken_at_the_bare_address_and_at_the_path() {
    let mut stage = Stage::start("calls-root", SPEAKER).await;
    let lounge = stage.lounge.clone();
    let (token, _call, _) = stage.join(&lounge).await;
    for path in ["/?v=8", "", "/gateway/voice?v=8", "/gateway/voice"] {
        let _bot = stage.voice_at(path, identify(&token)).await;
        let mut pipe = stage.dialed().await;
        assert_eq!(pipe.path, "/v1/voice", "{path}");
        assert_eq!(pipe.next().await, identify(&token), "{path}");
    }
}

#[tokio::test]
async fn only_a_websocket_handshake_is_taken_from_the_front_page() {
    let stage = Stage::start("calls-front", SPEAKER).await;
    let client = reqwest::Client::new();
    let page = format!("http://{}/", stage.addr);
    for (query, upgrade) in [("", false), ("?v=8", false), ("", true), ("?icon", true)] {
        let mut asked = client.get(format!("{page}{query}"));
        if upgrade {
            asked = asked
                .header("connection", "upgrade")
                .header("upgrade", "websocket");
        }
        let said = asked.send().await.unwrap();
        let text = said.text().await.unwrap();
        assert!(!text.contains("websocket"), "{query} {upgrade}: {text}");
        if !query.contains("icon") {
            assert!(text.contains("<h1>"), "{query} {upgrade}: {text}");
        }
    }
}
