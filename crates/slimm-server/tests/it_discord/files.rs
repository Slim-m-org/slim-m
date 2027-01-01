// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files, sent as a form with the message beside them.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::body::{Body, Bytes};
use axum::http::Request;
use hmac::{Hmac, Mac};
use serde_json::json;
use sha2::Sha256;
use slimm_server::media::Media;
use tower::ServiceExt;

use super::description::judge;
use super::support::app::TestApp;
use super::webhooks::{MANAGES, address, make, native_webhook};
use super::world::{PLAIN, World};

pub fn form(payload: &str, files: &[(&str, &str, &str)]) -> String {
    let mut body = format!(
        "--b\r\nContent-Disposition: form-data; name=\"payload_json\"\r\nContent-Type: application/json\r\n\r\n{payload}\r\n"
    );
    for (field, name, text) in files {
        body += &format!(
            "--b\r\nContent-Disposition: form-data; name=\"{field}\"; filename=\"{name}\"\r\nContent-Type: text/plain\r\n\r\n{text}\r\n"
        );
    }
    body + "--b--\r\n"
}

#[tokio::test]
async fn a_file_alone_makes_a_message_and_can_be_fetched() {
    let world = World::start("files").await;
    let path = format!("/channels/{}/messages", world.general);
    let payload = json!({"attachments": [{"id": 0, "description": "the list"}]}).to_string();
    let request = Request::post(format!("/api/v10{path}"))
        .header("authorization", format!("Bot {}", world.bot))
        .header("host", "bots.example")
        .header("content-type", "multipart/form-data; boundary=b")
        .body(Body::from(form(
            &payload,
            &[("files[0]", "list.txt", "one two")],
        )));
    let reply = world.raw(request.unwrap()).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    judge("POST", &path, reply.status, &reply.body);
    let file = &reply.body["attachments"][0];
    assert_eq!(
        (&file["filename"], &file["size"]),
        (&json!("list.txt"), &json!(7))
    );

    let url = file["url"].as_str().unwrap();
    let local = url
        .split_once("bots.example")
        .expect("an address on this host")
        .1;
    let fetched = world
        .raw(Request::get(local).body(Body::empty()).unwrap())
        .await;
    assert_eq!(fetched.status, 200);
}

/// As DiscordPHP writes a form: bare line feeds, names without quotes, and a boundary that begins
/// with dashes of its own.
#[tokio::test]
async fn a_form_with_bare_line_feeds_is_taken_and_its_files_stay_as_they_are() {
    let world = World::start("files-feeds").await;
    let edge = "--DiscordPHPSendFileBoundary";
    let part = format!("--{edge}\nContent-Disposition: form-data; name=");
    let text =
        format!("{part}payload_json\nContent-Type: application/json\n\n{{\"content\":\"hi\"}}\n");
    let lines = "\none\r\n\n--\n\ntwo\n";
    let file = format!("{part}files[0]; filename=a.txt\nContent-Type: text/plain\n\n{lines}\n");
    let send = async |body: String| {
        let request = Request::post(format!("/api/v10/channels/{}/messages", world.general))
            .header("authorization", format!("Bot {}", world.bot))
            .header("host", "bots.example")
            .header(
                "content-type",
                format!("multipart/form-data; boundary={edge}"),
            )
            .body(Body::from(body));
        world.raw(request.unwrap()).await
    };
    let alone = send(format!("{text}--{edge}--\n")).await;
    assert_eq!(alone.status, 200, "{}", alone.body);
    assert_eq!(alone.body["content"], "hi");

    let both = send(format!("{text}{file}--{edge}--\n")).await;
    assert_eq!(both.status, 200, "{}", both.body);
    let sent = &both.body["attachments"][0];
    assert_eq!(
        (&sent["filename"], &sent["size"]),
        (&json!("a.txt"), &json!(lines.len()))
    );
    let url = sent["url"].as_str().unwrap();
    let local = url.split_once("bots.example").unwrap().1;
    let stored = Request::get(local).body(Body::empty()).unwrap();
    let stored = world.app.router.clone().oneshot(stored).await.unwrap();
    let stored = axum::body::to_bytes(stored.into_body(), 1 << 10).await;
    assert_eq!(stored.unwrap(), lines);
}

/// The longest RFC 2046 allows, for a route that takes files and one that reads past them.
#[tokio::test]
async fn a_boundary_is_as_long_as_the_standard_allows() {
    let world = World::with("files-boundary", MANAGES).await;
    let (id, token) = native_webhook(&world).await;
    let routes = [
        format!("/channels/{}/messages", world.general),
        format!("/webhooks/{id}/{token}?wait=true"),
    ];
    for route in routes {
        for (length, status) in [(70, 200), (71, 400)] {
            let edge = "e".repeat(length);
            let head = format!(
                "--{edge}\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n\r\n"
            );
            let body = format!("{head}{{\"content\":\"hi\"}}\r\n--{edge}--\r\n");
            let mut request = posted(&world, body.into());
            *request.uri_mut() = format!("/api/v10{route}").parse().unwrap();
            let kind = format!("multipart/form-data; boundary={edge}");
            let kind = kind.parse().unwrap();
            request.headers_mut().insert("content-type", kind);
            let reply = world.raw(request).await;
            assert_eq!(reply.status, status, "{route} {length}: {}", reply.body);
        }
    }
}

pub fn posted(world: &World, body: Body) -> Request<Body> {
    Request::post(format!("/api/v10/channels/{}/messages", world.general))
        .header("authorization", format!("Bot {}", world.bot))
        .header("content-type", "multipart/form-data; boundary=b")
        .body(body)
        .unwrap()
}

/// Pieces of one MiB, made as they are read, and how many were.
fn pieces(head: &str, count: usize, tail: &str) -> (Body, Arc<AtomicUsize>) {
    repeated(head, (Bytes::from(vec![b' '; 1 << 20]), count), tail)
}

fn repeated(head: &str, (piece, count): (Bytes, usize), tail: &str) -> (Body, Arc<AtomicUsize>) {
    let read = Arc::new(AtomicUsize::new(0));
    let counted = read.clone();
    let middle = (0..count).map(move |_| {
        counted.fetch_add(1, Ordering::Relaxed);
        piece.clone()
    });
    let all = std::iter::once(Bytes::from(head.to_owned()))
        .chain(middle)
        .chain([Bytes::from(tail.to_owned())]);
    let all = futures_util::stream::iter(all.map(Ok::<_, std::io::Error>));
    (Body::from_stream(all), read)
}

const JSON_PART: &str = "--b\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n\r\n";

#[tokio::test]
async fn a_forms_json_is_limited_while_it_is_read() {
    let world = World::start("files-json").await;
    let head = format!("{JSON_PART}{{\"content\":\"hi\"");
    for end in ["\r\n", "\n"] {
        let (head, tail) = (head.replace("\r\n", end), format!("}}{end}--b--{end}"));
        let (body, read) = pieces(&head, 300, &tail);
        let reply = world.raw(posted(&world, body)).await;
        assert_eq!(
            (reply.status.as_u16(), &reply.body["code"]),
            (413, &json!(40005))
        );
        let read = read.load(Ordering::Relaxed);
        assert!(read < 8, "{read} MiB were read first");
    }
}

#[tokio::test]
async fn a_form_is_limited_as_a_whole() {
    let media = Media::for_tests().with_attachment_max(1024);
    let app = TestApp::start_with("discord-files-whole", |state| state.media(media)).await;
    let world = World::in_app(app, PLAIN).await;
    // A field nobody asked for is read past, and still counts.
    let head = "--b\r\nContent-Disposition: form-data; name=\"other\"\r\n\r\n";
    for end in ["\r\n", "\n"] {
        let (head, tail) = (head.replace("\r\n", end), format!("{end}--b--{end}"));
        let (body, read) = pieces(&head, 300, &tail);
        let reply = world.raw(posted(&world, body)).await;
        assert_eq!(reply.status, 413, "{}", reply.body);
        let read = read.load(Ordering::Relaxed);
        assert!(read < 8, "{read} MiB were read first");
    }
}

#[tokio::test]
async fn what_stands_around_the_parts_has_its_own_limit() {
    let world = World::with("files-around", MANAGES).await;
    let own = format!("/api/v10/channels/{}/messages", world.general);
    let hook = format!("/api/v10{}", address(&make(&world, "h").await));
    for end in ["\r\n", "\n"] {
        let header = format!("--b{end}A: ");
        let second = format!("--b{end}A: 1{end}{end}x{end}--b{end}A: ");
        let blank = format!("{end}{end}x{end}--b--{end}");
        let whole = JSON_PART.replace("\r\n", end);
        let whole = format!("{whole}{{\"content\":\"hi\"}}{end}--b--{end}");
        for head in [&header, &second, "no boundary", "--b", &whole] {
            for path in [&own, &hook] {
                let (body, read) = pieces(head, 300, &blank);
                let mut request = posted(&world, body);
                *request.uri_mut() = path.parse().unwrap();
                if path == &hook {
                    request.headers_mut().remove("authorization");
                }
                let reply = world.raw(request).await;
                assert_eq!(reply.status, 400, "{head:?}: {}", reply.body);
                let read = read.load(Ordering::Relaxed);
                assert!(read < 8, "{read} MiB were read first");
            }
        }
        let tiny = format!("--b{end}Content-Disposition: form-data; name=\"x\"{end}{end}{end}");
        let tiny = tiny.repeat((1 << 20) / tiny.len());
        let (body, read) = repeated("", (tiny.into(), 300), &format!("--b--{end}"));
        assert_eq!(world.raw(posted(&world, body)).await.status, 400);
        let read = read.load(Ordering::Relaxed);
        assert!(read < 8, "{read} MiB of parts were read first");
    }
}

#[tokio::test]
async fn a_form_says_its_json_once() {
    let world = World::start("files-twice").await;
    let one = format!("{JSON_PART}{{\"content\":\"a\"}}\r\n");
    let body = Body::from(format!("{one}{one}--b--\r\n"));
    let reply = world.raw(posted(&world, body)).await;
    assert_eq!(reply.status, 400);
    assert!(reply.body["errors"]["payload_json"].is_object());
}

#[tokio::test]
async fn a_file_link_ends_and_cannot_be_made_to_last() {
    let world = World::start("file-link").await;
    let sent = world
        .raw(posted(
            &world,
            Body::from(form("{}", &[("files[0]", "a.txt", "one")])),
        ))
        .await;
    let url = sent.body["attachments"][0]["url"].as_str().unwrap();
    let local = &url[url.find("/cdn/").unwrap()..];
    let part = |name: &str| {
        let rest = &local[local.find(name).unwrap() + name.len()..];
        rest.split('&').next().unwrap().to_owned()
    };
    let (until, reader, hash) = (part("ex="), part("is="), part("&a="));
    let until = i64::from_str_radix(&until, 16).unwrap();
    let day = 24 * 60 * 60 * 1000;
    let left = until - super::world::now_ms();
    assert!((day - 60_000..=2 * day).contains(&left), "{left}");
    let key = world.app.store.discord_key().await.unwrap();
    let sign = |until: i64| {
        let mut mac = Hmac::<Sha256>::new_from_slice(&key).unwrap();
        mac.update(b"file");
        mac.update(uuid::Uuid::parse_str(&reader).unwrap().as_bytes());
        mac.update(&until.to_be_bytes());
        mac.update(hash.as_bytes());
        let tag = mac.finalize().into_bytes();
        tag.iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>()
    };
    let path = &local[..local.find('?').unwrap()];
    let fetch = async |until: i64, hm: String| {
        let link = format!("{path}?ex={until:x}&is={reader}&a={hash}&hm={hm}");
        let request = Request::get(link).body(Body::empty()).unwrap();
        world.raw(request).await.status.as_u16()
    };
    let soon = super::world::now_ms() + 60_000;
    assert_eq!(fetch(soon, sign(soon)).await, 200);
    assert_eq!(fetch(until + day, sign(until)).await, 404);
    let past = super::world::now_ms() - 1;
    assert_eq!(fetch(past, sign(past)).await, 404);
}

/// RoboDanny loads its own picture while it starts, and has no moderation without it.
#[tokio::test]
async fn somebody_without_a_picture_has_discords_stand_in_for_one() {
    let world = World::start("file-no-picture").await;
    let fetch = async |name: &str| {
        let path = format!("/cdn/embed/avatars/{name}");
        let request = Request::get(path).body(Body::empty()).unwrap();
        let answer = world.app.router.clone().oneshot(request).await.unwrap();
        let status = answer.status().as_u16();
        let bytes = axum::body::to_bytes(answer.into_body(), usize::MAX).await;
        (status, bytes.unwrap())
    };
    let mut seen = std::collections::HashSet::new();
    for number in 0..6 {
        let (status, bytes) = fetch(&format!("{number}.png?size=64")).await;
        assert_eq!(status, 200);
        let picture = image::load_from_memory(&bytes).unwrap();
        assert_eq!((picture.width(), picture.height()), (256, 256));
        assert!(seen.insert(bytes), "{number} looks like another");
    }
    for none in ["6.png", "x.png", "1"] {
        assert_eq!(fetch(none).await.0, 404, "{none}");
    }
}

#[tokio::test]
async fn a_video_tells_a_bot_the_size_it_is_shown_at() {
    let world = World::start("file-video-size").await;
    let owner = world.app.admin.token.clone();
    let video = super::support::video_files::phone_video();
    let upload = Request::post("/attachments?filename=clip.mp4")
        .header("authorization", format!("Bearer {owner}"))
        .body(Body::from(video));
    let uploaded = world.raw(upload.unwrap()).await;
    assert_eq!(uploaded.status, 201, "{}", uploaded.body);
    let path = format!("/channels/{}/messages", world.general_uuid);
    let message = json!({
        "id": uuid::Uuid::now_v7(), "content": "", "attachment_ids": [uploaded.body["id"]],
    });
    world.native(&owner, "POST", &path, message).await;

    let read = world
        .get(&format!("/channels/{}/messages", world.general))
        .await;
    let file = &read[0]["attachments"][0];
    assert_eq!(
        (&file["width"], &file["height"]),
        (&json!(1080), &json!(1920)),
        "{file}"
    );
}
