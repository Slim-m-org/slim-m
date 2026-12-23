// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A connection that speaks Erlang's terms in place of JSON, as erlpack and nyxx open one.

use std::net::SocketAddr;
use std::time::Duration;

use flate2::{Decompress, FlushDecompress};
use futures_util::{SinkExt, StreamExt};
use serde_json::{Map, Value, json};
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message;

use super::socket::{EVERYTHING, Live, listen};
use super::support::ws::Client;
use super::world::World;

/// A term as erlpack hands it to a bot: names as text, and large numbers as text as well.
fn unpack(rest: &mut &[u8]) -> Value {
    fn take<'a>(rest: &mut &'a [u8], count: usize) -> &'a [u8] {
        let (taken, left) = rest.split_at(count);
        *rest = left;
        taken
    }
    let long = |rest: &mut &[u8]| u32::from_be_bytes(take(rest, 4).try_into().unwrap()) as usize;
    let tag = take(rest, 1)[0];
    match tag {
        70 => json!(f64::from_be_bytes(take(rest, 8).try_into().unwrap())),
        97 => json!(take(rest, 1)[0]),
        98 => json!(i32::from_be_bytes(take(rest, 4).try_into().unwrap())),
        100 => {
            let size = u16::from_be_bytes(take(rest, 2).try_into().unwrap());
            match take(rest, size.into()) {
                b"nil" => Value::Null,
                b"true" => json!(true),
                b"false" => json!(false),
                name => json!(std::str::from_utf8(name).unwrap()),
            }
        }
        106 => json!([]),
        108 => {
            let count = long(rest);
            let list = (0..count).map(|_| unpack(rest)).collect();
            assert_eq!(take(rest, 1), [106]);
            Value::Array(list)
        }
        109 => {
            let size = long(rest);
            json!(std::str::from_utf8(take(rest, size)).unwrap())
        }
        110 => {
            let (size, sign) = (take(rest, 1)[0], take(rest, 1)[0]);
            assert_eq!(sign, 0);
            let mut bytes = [0; 8];
            bytes[..size.into()].copy_from_slice(take(rest, size.into()));
            let number = u64::from_le_bytes(bytes);
            match size > 4 {
                true => json!(number.to_string()),
                false => json!(number),
            }
        }
        116 => {
            let count = long(rest);
            let mut map = Map::new();
            for _ in 0..count {
                let key = unpack(rest).as_str().unwrap().to_owned();
                map.insert(key, unpack(rest));
            }
            Value::Object(map)
        }
        _ => panic!("tag {tag} is none that Discord sends"),
    }
}

struct Erlang {
    socket: Client,
    packing: &'static str,
    inflate: Decompress,
    is_open: bool,
}

impl Erlang {
    async fn open(addr: SocketAddr, packing: &'static str) -> Self {
        let address = format!("ws://{addr}/gateway/?v=10&encoding=etf{packing}");
        let (socket, _) = connect_async(address).await.unwrap();
        let mut erlang = Self {
            socket,
            packing,
            inflate: Decompress::new(true),
            is_open: false,
        };
        assert_eq!(erlang.frame().await.unwrap()["op"], 10);
        erlang
    }

    /// The next frame, or the code the server closed with.
    async fn frame(&mut self) -> Result<Value, u16> {
        let next = tokio::time::timeout(Duration::from_secs(10), self.socket.next()).await;
        let packed = match next.expect("a frame within ten seconds") {
            Some(Ok(Message::Binary(bytes))) => bytes,
            Some(Ok(Message::Close(Some(close)))) => return Err(close.code.into()),
            other => panic!("not a binary frame: {other:?}"),
        };
        let term = match self.packing {
            "" => packed.to_vec(),
            "&compress=zlib-stream" => {
                let mut out = Vec::with_capacity(1 << 20);
                let done = FlushDecompress::Sync;
                self.inflate
                    .decompress_vec(&packed, &mut out, done)
                    .unwrap();
                out
            }
            // Every block of this server's zstd holds its bytes as they are.
            _ => {
                let opening = if self.is_open { 0 } else { 6 };
                let mut rest = &packed[opening..];
                let mut out = Vec::new();
                while let [a, b, c, after @ ..] = rest {
                    let size = u32::from_le_bytes([*a, *b, *c, 0]) as usize >> 3;
                    out.extend(&after[..size]);
                    rest = &after[size..];
                }
                out
            }
        };
        self.is_open = true;
        let mut rest = term.strip_prefix(&[131]).expect("the version");
        let frame = unpack(&mut rest);
        assert!(rest.is_empty());
        Ok(frame)
    }

    async fn next(&mut self, name: &str) -> Value {
        loop {
            let mut frame = self.frame().await.unwrap();
            if frame["t"] == name {
                return frame["d"].take();
            }
        }
    }

    async fn send(&mut self, term: Vec<u8>) {
        self.socket.send(Message::Binary(term)).await.unwrap();
    }

    async fn identify(&mut self, token: &str) {
        let who = json!({"op": 2, "d": {"token": token, "intents": EVERYTHING, "shard": [0, 1],
            "properties": {"os": "linux"}}});
        self.send(pack(&who)).await;
    }
}

/// As erlpack writes a frame of a bot.
fn pack(frame: &Value) -> Vec<u8> {
    fn sized(out: &mut Vec<u8>, tag: u8, size: usize) {
        out.push(tag);
        out.extend((size as u32).to_be_bytes());
    }
    fn text(out: &mut Vec<u8>, text: &str) {
        sized(out, 109, text.len());
        out.extend(text.as_bytes());
    }
    fn put(out: &mut Vec<u8>, value: &Value) {
        match value {
            Value::Null => out.extend(b"\x73\x03nil"),
            Value::Bool(true) => out.extend(b"\x73\x04true"),
            Value::Bool(false) => out.extend(b"\x73\x05false"),
            Value::Number(number) => match number.as_i64().unwrap() {
                small @ 0..=255 => out.extend([97, small as u8]),
                number => {
                    out.push(98);
                    out.extend(i32::try_from(number).unwrap().to_be_bytes());
                }
            },
            Value::String(said) => text(out, said),
            Value::Array(list) if list.is_empty() => out.push(106),
            Value::Array(list) => {
                sized(out, 108, list.len());
                list.iter().for_each(|one| put(out, one));
                out.push(106);
            }
            Value::Object(map) => {
                sized(out, 116, map.len());
                for (key, value) in map {
                    text(out, key);
                    put(out, value);
                }
            }
        }
    }
    let mut out = vec![131];
    put(&mut out, frame);
    out
}

#[tokio::test]
async fn a_bot_hears_in_terms_what_another_hears_in_json() {
    let world = World::start("etf-same").await;
    let addr = listen(&world).await;
    let mut json = Live::open(addr, "").await;
    json.identify(&world.bot, EVERYTHING).await;
    let guild = json.next("GUILD_CREATE").await;
    for packing in ["", "&compress=zlib-stream", "&compress=zstd-stream"] {
        let mut erlang = Erlang::open(addr, packing).await;
        erlang.identify(&world.bot).await;
        let ready = erlang.next("READY").await;
        assert_eq!(ready["user"], json.ready["user"], "{packing}");
        assert_eq!(erlang.next("GUILD_CREATE").await, guild, "{packing}");

        let said = json!({"content": "1585267076865310447"});
        let sent = world.say(said).await;
        let heard = erlang.next("MESSAGE_CREATE").await;
        assert_eq!(heard["content"], "1585267076865310447");
        assert_eq!(heard["id"], sent["id"]);
        assert_eq!(heard, json.next("MESSAGE_CREATE").await, "{packing}");

        let ask = json!({"guild_id": guild["id"], "user_ids": [ready["user"]["id"]],
            "limit": 0, "query": null, "nonce": "n"});
        erlang.send(pack(&json!({"op": 8, "d": ask}))).await;
        let chunk = erlang.next("GUILD_MEMBERS_CHUNK").await;
        assert_eq!(chunk["members"][0]["user"]["id"], ready["user"]["id"]);

        erlang.send(pack(&json!({"op": 1, "d": 3}))).await;
        let ack = erlang.frame().await.unwrap();
        assert_eq!(ack, json!({"t": null, "s": null, "op": 11, "d": null}));
    }
}

#[tokio::test]
async fn a_session_goes_on_in_the_other_encoding() {
    let world = World::start("etf-resume").await;
    let addr = listen(&world).await;
    let mut json = Live::open(addr, "").await;
    json.identify(&world.bot, EVERYTHING).await;
    json.next("GUILD_CREATE").await;
    let (session, seen) = json.cut();
    let sent = world.say(json!({"content": "while it was away"})).await;
    let mut erlang = Erlang::open(addr, "").await;
    let back = json!({"token": world.bot, "session_id": session, "seq": seen});
    erlang.send(pack(&json!({"op": 6, "d": back}))).await;
    assert_eq!(erlang.next("MESSAGE_CREATE").await["id"], sent["id"]);
    erlang.next("RESUMED").await;
}

#[tokio::test]
async fn what_does_not_decode_ends_the_connection_with_4002() {
    let world = World::start("etf-refused").await;
    let addr = listen(&world).await;
    let beat = json!({"op": 1, "d": null});
    let with_atoms = b"\x83\x74\x00\x00\x00\x01\x73\x02op\x61\x01".to_vec();
    let packed = b"\x83\x50\x00\x00\x00\x02\x78\x9c".to_vec();
    let text = beat.to_string();
    for (what, message) in [
        ("JSON as text", Message::Text(text.clone())),
        ("JSON in binary", Message::Binary(text.clone().into_bytes())),
        ("names as keys", Message::Binary(with_atoms)),
        ("a packed term", Message::Binary(packed)),
        ("nothing", Message::Binary(Vec::new())),
    ] {
        let mut erlang = Erlang::open(addr, "").await;
        erlang.socket.send(message).await.unwrap();
        assert_eq!(erlang.frame().await, Err(4002), "{what}");
    }
    let mut json = Live::open(addr, "").await;
    json.send_bytes(pack(&beat)).await;
    assert!(json.frame().await.is_none());
    assert_eq!(json.closed, Some(4002));
}
