// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A file somebody gives a bot in a form: its address is enough, for that bot, that file and a
//! quarter of an hour.

use std::io::Write;
use std::sync::{Arc, Mutex};

use axum::body::Body;
use axum::http::{HeaderMap, Request};
use serde_json::{Value, json};
use slimm_server::components::INTERACTION_WINDOW_MS;
use slimm_server::http::link_preview::LinkPreviews;
use slimm_server::hub::Hub;
use slimm_server::media::Media;
use slimm_server::release_private_files;
use slimm_server::state::AppState;
use tower::ServiceExt;
use uuid::Uuid;

use super::form_menus::Form;
use super::hidden::hide;
use super::support::app::{TestApp, builder};
use super::support::ws::read_frame_of_type;
use super::world::{PLAIN, World, make_bot, now_ms};

/// Small enough to write here, and a picture by its first bytes.
const PICTURE: &[u8] = b"\x89PNG\r\n\x1a\n0123456789";

struct Given {
    form: Form,
    state: AppState,
    /// The file's id in the app.
    file: String,
    /// What the bot was sent, and the address in it.
    data: Value,
    address: String,
}

struct Got {
    status: u16,
    headers: HeaderMap,
    bytes: Vec<u8>,
}

async fn get(world: &World, request: axum::http::request::Builder) -> Got {
    let request = request.body(Body::empty()).unwrap();
    let answer = world.app.router.clone().oneshot(request).await.unwrap();
    let (status, headers) = (answer.status().as_u16(), answer.headers().clone());
    let bytes = axum::body::to_bytes(answer.into_body(), 1 << 20).await;
    let bytes = bytes.unwrap().to_vec();
    Got {
        status,
        headers,
        bytes,
    }
}

async fn upload(world: &World, token: &str, name: &str) -> String {
    let request = Request::post(format!("/attachments?filename={name}"))
        .header("authorization", format!("Bearer {token}"))
        .body(Body::from(PICTURE));
    let said = world.raw(request.unwrap()).await;
    assert!(said.status.is_success(), "{}", said.body);
    said.body["id"].as_str().unwrap().to_owned()
}

/// A form with a file in it, up to where it is sent.
async fn picked(name: &str, menu: Value) -> Given {
    let (hub, media) = (Hub::new(), Media::for_tests());
    let links = LinkPreviews::for_test();
    links.set_override(Some(true));
    let app = TestApp::start_with(name, |state| {
        state
            .hub(hub.clone())
            .media(media.clone())
            .link_previews(links)
    });
    let app = app.await;
    let state = builder(app.store.clone()).hub(hub).media(media).build();
    let mut form = Form::ready(app).await;
    form.open(vec![menu]).await;
    let world = &form.stage.world;
    let file = upload(world, &world.app.member.token, "cat.png").await;
    Given {
        form,
        state,
        file,
        data: Value::Null,
        address: String::new(),
    }
}

async fn given(name: &str) -> Given {
    let mut given = picked(name, json!({"type": 19, "custom_id": "proof"})).await;
    let choices = json!({"proof": [given.file]});
    given.data = given.form.filled(choices).await;
    let id = &given.data["components"][0]["component"]["values"][0];
    let file = &given.data["resolved"]["attachments"][id.as_str().unwrap()];
    let url = file["url"].as_str().expect("an address");
    given.address = url[url.find("/cdn/").unwrap()..].to_owned();
    given
}

impl Given {
    fn world(&self) -> &World {
        &self.form.stage.world
    }

    async fn status(&self, address: &str) -> u16 {
        get(self.world(), Request::get(address)).await.status
    }

    async fn is_stored(&self) -> bool {
        let sha: Vec<u8> = (0..32)
            .map(|at| u8::from_str_radix(&self.file[2 * at..2 * at + 2], 16).unwrap())
            .collect();
        let store = &self.world().app.store;
        store.attachment_summary(&sha).await.unwrap().is_some()
    }

    /// One part of the address's query.
    fn part(&self, name: &str) -> String {
        let query = self.address.split_once('?').unwrap().1;
        let parts = url::form_urlencoded::parse(query.as_bytes());
        let mut parts = parts.filter(|(key, _)| key == name);
        parts.next().unwrap().1.into_owned()
    }
}

#[tokio::test]
async fn the_bot_is_told_of_the_file_and_the_address_alone_loads_it() {
    let given = given("form-file").await;
    let (id, file) = given.data["resolved"]["attachments"]
        .as_object()
        .unwrap()
        .iter()
        .next()
        .unwrap();
    assert_eq!(&file["id"], id);
    assert_eq!(
        (&file["filename"], &file["size"]),
        (&json!("cat.png"), &json!(PICTURE.len()))
    );
    assert_eq!(
        (&file["ephemeral"], &file["proxy_url"]),
        (&json!(true), &file["url"])
    );
    super::description::is_a("AttachmentResponse", file);

    let got = get(given.world(), Request::get(&given.address)).await;
    assert_eq!((got.status, got.bytes.as_slice()), (200, PICTURE));
    assert_eq!(got.headers["cache-control"], "private, no-store");
    assert_eq!(got.headers["x-content-type-options"], "nosniff");
    let kept = got.headers["content-disposition"].to_str().unwrap();
    assert!(kept.starts_with("attachment;"), "{kept}");
}

#[tokio::test]
async fn heads_and_ranges_follow_the_same_rule() {
    let given = given("form-file-parts").await;
    let world = given.world();
    let head = |address: &str| Request::head(address);
    let part = |address: &str| Request::get(address).header("range", "bytes=1-3");
    let got = get(world, head(&given.address)).await;
    assert_eq!((got.status, got.bytes.len()), (200, 0));
    assert_eq!(got.headers["cache-control"], "private, no-store");
    let got = get(world, part(&given.address)).await;
    assert_eq!((got.status, got.bytes.as_slice()), (206, &b"PNG"[..]));
    assert_eq!(got.headers["cache-control"], "private, no-store");
    let kept = got.headers["content-disposition"].to_str().unwrap();
    assert!(kept.starts_with("attachment;"), "{kept}");
    let changed = given.address.replace("&p=2", "&p=1");
    for request in [head(&changed), part(&changed)] {
        assert_eq!(get(world, request).await.status, 404);
    }
}

#[tokio::test]
async fn the_address_is_for_one_bot_one_file_and_one_time() {
    let given = given("form-file-signed").await;
    let world = given.world();
    let (_, other) = make_bot(&world.app, "other", PLAIN).await;
    let end = i64::from_str_radix(&given.part("ex"), 16).unwrap();
    let another = "ab".repeat(32);
    let hash = given.part("a");
    let is = given.part("is");
    let other = Uuid::parse_str(&other).unwrap().simple().to_string();
    for (what, from, to) in [
        ("another bot", is.as_str(), other.as_str()),
        ("another file", &hash, &another),
        (
            "a later time",
            &format!("ex={end:x}"),
            &format!("ex={:x}", end + 1),
        ),
        ("a file on a message", "&p=2", ""),
        ("one of a private answer", "&p=2", "&p=1"),
        ("another spelling", "&p=2", "&p=02"),
    ] {
        let changed = given.address.replace(from, to);
        assert_ne!(changed, given.address, "{what}");
        assert_eq!(given.status(&changed).await, 404, "{what}");
    }
    assert_eq!(given.status(&given.address).await, 200);
}

#[tokio::test]
async fn it_ends_a_quarter_of_an_hour_after_the_form_was_sent() {
    let before = now_ms();
    let given = given("form-file-end").await;
    let end = i64::from_str_radix(&given.part("ex"), 16).unwrap();
    let window = before + INTERACTION_WINDOW_MS..=now_ms() + INTERACTION_WINDOW_MS;
    assert!(window.contains(&end), "{end}");
    release_private_files(&given.state).await;
    assert!(given.is_stored().await, "not over yet");
    let held = given.state.hub.form_files();
    let ended = held.take_ended(end - 1);
    assert!(ended.is_empty(), "{ended:?}");
    assert_eq!(held.take_ended(end).len(), 1);
    assert_eq!(given.status(&given.address).await, 404);
}

#[tokio::test]
async fn a_file_nothing_else_has_is_deleted_when_it_is_over() {
    let given = given("form-file-over").await;
    let held = given.state.hub.form_files();
    let bot = slimm_server::ids::UserId(Uuid::parse_str(&given.world().bot_uuid).unwrap());
    let mut old = held.given_to(bot, &given.file, now_ms()).remove(0);
    held.take_ended(i64::MAX);
    // The same one, given so long ago that it is over now.
    old.sent_at -= INTERACTION_WINDOW_MS;
    held.hold(old.clone());
    release_private_files(&given.state).await;
    assert!(given.is_stored().await, "uploaded since");
    let earlier = "UPDATE attachment_uploaders SET uploaded_at = uploaded_at - 3600000";
    sqlx::query(earlier)
        .execute(&given.world().app.pool)
        .await
        .unwrap();
    held.hold(old);
    release_private_files(&given.state).await;
    assert!(!given.is_stored().await);
}

#[tokio::test]
async fn a_bot_that_loses_the_channel_loses_the_file() {
    let given = given("form-file-hidden").await;
    hide(given.world(), &given.world().general_uuid).await;
    assert_eq!(given.status(&given.address).await, 404);
}

#[tokio::test]
async fn a_bot_with_a_new_token_loses_the_file() {
    let given = given("form-file-token").await;
    let world = given.world();
    let path = format!("/bots/{}/token", world.bot_uuid);
    let made = world
        .native(&world.app.admin.token, "POST", &path, json!({}))
        .await;
    assert!(made["token"].is_string(), "{made}");
    assert_eq!(given.status(&given.address).await, 404);
}

#[tokio::test]
async fn a_bot_that_is_removed_loses_the_file() {
    let given = given("form-file-removed").await;
    let world = given.world();
    let path = format!("/members/{}/removal", world.bot_uuid);
    world
        .native(&world.app.admin.token, "PUT", &path, json!({}))
        .await;
    assert_eq!(given.status(&given.address).await, 404);
}

#[tokio::test]
async fn nobody_but_the_bot_may_fetch_or_post_it() {
    let given = given("form-file-others").await;
    let world = given.world();
    let path = format!("/attachments/{}", given.file);
    let as_one = |token: &str| {
        let token = format!("Bearer {token}");
        Request::get(&path).header("authorization", token)
    };
    assert_eq!(
        get(world, as_one(&world.bot)).await.status,
        200,
        "with its token"
    );
    assert_eq!(get(world, as_one(&world.app.admin.token)).await.status, 404);
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    assert_eq!(get(world, as_one(&other)).await.status, 404);

    let path = format!("/channels/{}/messages", world.general_uuid);
    let body = json!({"id": Uuid::now_v7(), "content": "x", "attachment_ids": [given.file]});
    let (status, said) = world.app.call("POST", &path, &world.bot, Some(body)).await;
    assert_eq!(status, 400, "{said}");
}

#[derive(Clone, Default)]
struct Written(Arc<Mutex<Vec<u8>>>);

impl Write for Written {
    fn write(&mut self, some: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(some);
        Ok(some.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

/// The whole life of an address: made, sent, used and refused.
#[tokio::test]
async fn the_address_is_in_no_log() {
    let written = Written::default();
    let to = written.clone();
    let subscriber = tracing_subscriber::fmt()
        .with_max_level(tracing::Level::TRACE)
        .with_writer(move || to.clone())
        .finish();
    let _until_the_end = tracing::subscriber::set_default(subscriber);
    let given = given("form-file-log").await;
    assert_eq!(given.status(&given.address).await, 200);
    let refused = given.address.replace("&p=2", "&p=1");
    assert_eq!(given.status(&refused).await, 404);

    let world = given.world();
    let body = json!({"content": format!("https://example.org{}", given.address)});
    world.say(body).await;
    let admin = &world.app.admin.token;
    let log = world
        .native(admin, "GET", "/space/audit-log", Value::Null)
        .await;
    let log = log.to_string() + &String::from_utf8_lossy(&written.0.lock().unwrap());
    assert!(
        log.contains("/attachments/{attachment_id}"),
        "requests are written down at all"
    );
    for part in [given.part("hm"), "hm=".to_owned()] {
        assert!(!log.contains(&part), "{part}");
    }
}

/// The bot posts the address for everybody, as a link and as a picture.
#[tokio::test]
async fn a_posted_address_becomes_no_picture_for_others() {
    let mut given = given("form-file-posted").await;
    let url = format!("https://example.org{}", given.address);
    let shown = json!({"content": url, "embeds": [{"title": "t", "image": {"url": url}}]});
    given.world().say(shown).await;
    let frame = read_frame_of_type(&mut given.form.client, "message.created").await;
    let embed = &frame["message"]["embeds"][0];
    assert!(
        embed["title"] == "t" && embed["image_token"].is_null(),
        "{frame}"
    );

    let world = given.world();
    let encoded: String = url::form_urlencoded::byte_serialize(url.as_bytes()).collect();
    let request = Request::get(format!("/link-preview?url={encoded}")).header(
        "authorization",
        format!("Bearer {}", world.app.member.token),
    );
    let got = get(world, request).await;
    let said = String::from_utf8_lossy(&got.bytes);
    assert_eq!(
        got.status, 400,
        "refused before anything is fetched: {said}"
    );
}

#[tokio::test]
async fn only_a_file_of_ones_own_that_the_field_takes_can_be_given() {
    let menu = json!({"type": 19, "custom_id": "proof", "file_types": [".png", "image/*"]});
    let given = picked("form-file-own", menu).await;
    let world = given.world();
    let field = &given.form.shown["form"]["fields"][0];
    assert_eq!(field["file_types"], json!([".png", "image/*"]));
    let request = Request::post("/attachments?filename=a.txt")
        .header(
            "authorization",
            format!("Bearer {}", world.app.member.token),
        )
        .body(Body::from("text"));
    let text = world.raw(request.unwrap()).await.body["id"].clone();
    let request = Request::post("/attachments?filename=b.png")
        .header("authorization", format!("Bearer {}", world.app.admin.token))
        .body(Body::from([PICTURE, b"of another"].concat()));
    let theirs = world.raw(request.unwrap()).await.body["id"].clone();
    let nobody = json!("ab".repeat(32));
    let mut said = Vec::new();
    for id in [&text, &theirs, &nobody] {
        let (status, answer) = given.form.submit(json!({"choices": {"proof": [id]}})).await;
        assert_eq!(status, 400, "{answer}");
        said.push(answer);
    }
    assert_eq!(said[1], said[2], "somebody else's is like none");
    let (status, _) = given
        .form
        .submit(json!({"choices": {"proof": [given.file]}}))
        .await;
    assert_eq!(status, 200);
}

/// A retry whose first answer was lost gives the bot no second quarter of an hour.
#[tokio::test]
async fn a_retry_gives_no_more_time() {
    let given = picked("form-file-retry", json!({"type": 19, "custom_id": "proof"})).await;
    let id = Uuid::now_v7().to_string();
    let answers = json!({"choices": {"proof": [given.file]}});
    for _ in 0..2 {
        let (status, said) = given.form.submit_as(&id, answers.clone()).await;
        assert_eq!(status, 200, "{said}");
    }
    let bot = slimm_server::ids::UserId(Uuid::parse_str(&given.world().bot_uuid).unwrap());
    let held = given.state.hub.form_files();
    assert_eq!(held.given_to(bot, &given.file, now_ms()).len(), 1);
}
