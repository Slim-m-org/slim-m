// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files on an answer only one person sees: who may fetch them, and for how long.

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::hub::Hub;
use slimm_server::ids::UserId;
use slimm_server::media::Media;
use slimm_server::permissions::Permissions;
use slimm_server::release_private_files;
use slimm_server::state::AppState;
use tower::ServiceExt;

use super::hidden::{deny, hide};
use super::interactions::{Stage, stage_in};
use super::support::app::{TestApp, builder};
use super::support::ws::{Client, read_frame_of_type};
use super::world::{PLAIN, Reply, World, make_bot, number};

const PRIVATE: i64 = 64;

struct Scene {
    stage: Stage,
    state: AppState,
    client: Client,
    /// The interaction that was answered.
    asked: Value,
    sent: Value,
    /// The file's id in the app.
    file: String,
}

async fn asked(name: &str) -> (Stage, AppState, Client, Value) {
    let (hub, media) = (Hub::new(), Media::for_tests());
    let app = TestApp::start_with(name, |state| state.hub(hub.clone()).media(media.clone())).await;
    let state = builder(app.store.clone()).hub(hub).media(media).build();
    let world = World::in_app(app, PLAIN).await;
    let mut stage = stage_in(world, json!({"name": "secret", "description": "x"})).await;
    let client = stage.client().await;
    let asked = stage.run(json!([]), None).await;
    (stage, state, client, asked)
}

async fn answer(stage: &Stage, asked: &Value, data: Value, files: &[(&str, &str, &str)]) -> Reply {
    let (id, token) = (asked["id"].as_str().unwrap(), asked["token"].as_str());
    let path = format!(
        "/interactions/{id}/{}/callback?with_response=1",
        token.unwrap()
    );
    let body = json!({"type": 4, "data": data});
    stage.world.form(("POST", &path), body, files).await
}

/// A private answer with one file on it.
async fn scene(name: &str) -> Scene {
    let (stage, state, mut client, asked) = asked(name).await;
    let files = [("files[0]", "SPOILER_card.txt", "your card")];
    let reply = answer(&stage, &asked, json!({"flags": PRIVATE}), &files).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    let sent = reply.body["resource"]["message"].clone();
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    let file = &frame["message"]["attachments"][0];
    assert_eq!(
        (&file["filename"], &file["spoiler"]),
        (&json!("card.txt"), &json!(true))
    );
    Scene {
        file: file["id"].as_str().unwrap().to_owned(),
        stage,
        state,
        client,
        asked,
        sent,
    }
}

async fn fetch(world: &World, path: &str, authorization: Option<&str>) -> (u16, String) {
    let mut request = Request::get(path);
    if let Some(value) = authorization {
        request = request.header("authorization", value);
    }
    let request = request.body(Body::empty()).unwrap();
    let answer = world.app.router.clone().oneshot(request).await.unwrap();
    let status = answer.status().as_u16();
    let bytes = axum::body::to_bytes(answer.into_body(), 1 << 20).await;
    (status, String::from_utf8(bytes.unwrap().into()).unwrap())
}

impl Scene {
    async fn as_person(&self, token: &str) -> (u16, String) {
        let path = format!("/attachments/{}", self.file);
        fetch(&self.stage.world, &path, Some(&format!("Bearer {token}"))).await
    }

    /// What the bot was told as the file's address.
    fn address(&self) -> String {
        let url = self.sent["attachments"][0]["url"].as_str().unwrap();
        url[url.find("/cdn/").unwrap()..].to_owned()
    }

    fn original(&self) -> String {
        format!("{}/messages/@original", self.stage.webhook(&self.asked))
    }

    async fn release(&self) {
        release_private_files(&self.state).await;
    }

    async fn is_stored(&self) -> bool {
        let sha: Vec<u8> = (0..32)
            .map(|at| u8::from_str_radix(&self.file[2 * at..2 * at + 2], 16).unwrap())
            .collect();
        let store = &self.stage.world.app.store;
        store.attachment_summary(&sha).await.unwrap().is_some()
    }
}

#[tokio::test]
async fn only_the_person_and_the_bot_get_the_file() {
    let scene = scene("private-file").await;
    let world = &scene.stage.world;
    let card = (200, "your card".to_owned());
    assert_eq!(scene.as_person(&world.app.member.token).await, card);
    let admin = &world.app.admin.token;
    assert_eq!(scene.as_person(admin).await.0, 404, "an administrator");

    let address = scene.address();
    assert_eq!(fetch(world, &address, None).await.0, 404, "the address");
    let own = format!("Bot {}", world.bot);
    assert_eq!(fetch(world, &address, Some(&own)).await, card);
    let (other, _) = make_bot(&world.app, "other", PLAIN).await;
    let other = format!("Bot {other}");
    assert_eq!(fetch(world, &address, Some(&other)).await.0, 404);
    let open = address.replace("&p=1", "");
    assert_ne!(open, address);
    assert_eq!(fetch(world, &open, None).await.0, 404, "a changed address");
}

#[tokio::test]
async fn seeing_the_file_does_not_let_the_person_post_it() {
    let scene = scene("private-file-post").await;
    let world = &scene.stage.world;
    let path = format!("/channels/{}/messages", world.general_uuid);
    let body = json!({"id": uuid::Uuid::now_v7(), "content": "x", "attachment_ids": [scene.file]});
    let member = &world.app.member.token;
    let (status, said) = world.app.call("POST", &path, member, Some(body)).await;
    assert_eq!(status, 400, "{said}");
}

#[tokio::test]
async fn the_file_goes_away_with_the_answer() {
    let scene = scene("private-file-gone").await;
    let world = &scene.stage.world;
    scene.release().await;
    assert!(scene.is_stored().await, "the answer is still there");
    let gone = world.call("DELETE", &scene.original(), Value::Null).await;
    assert_eq!(gone.status, 204, "{}", gone.body);
    assert_eq!(scene.as_person(&world.app.member.token).await.0, 404);
    scene.release().await;
    assert!(!scene.is_stored().await);
    let own = format!("Bot {}", world.bot);
    assert_eq!(fetch(world, &scene.address(), Some(&own)).await.0, 404);
}

#[tokio::test]
async fn a_file_that_is_somewhere_else_too_stays_there() {
    let scene = scene("private-file-shared").await;
    let world = &scene.stage.world;
    let path = format!("/channels/{}/messages", world.general);
    let files = [("files[0]", "card.txt", "your card")];
    let open = world.form(("POST", &path), json!({}), &files).await;
    assert_eq!(open.status, 200, "{}", open.body);
    world.call("DELETE", &scene.original(), Value::Null).await;
    scene.release().await;
    assert_eq!(scene.as_person(&world.app.admin.token).await.0, 200);
    let url = open.body["attachments"][0]["url"].as_str().unwrap();
    let address = &url[url.find("/cdn/").unwrap()..];
    assert_eq!(fetch(world, address, None).await.0, 200);
}

#[tokio::test]
async fn an_edit_adds_a_file_and_takes_one_away() {
    let mut scene = scene("private-file-edit").await;
    let first = scene.file.clone();
    let more = [("files[0]", "b.txt", "another")];
    let original = scene.original();
    let world = &scene.stage.world;
    let both = world.form(("PATCH", &original), json!({}), &more).await;
    assert_eq!(both.status, 200, "{}", both.body);
    let files = both.body["attachments"].as_array().unwrap();
    let names: Vec<_> = files.iter().map(|file| &file["filename"]).collect();
    assert_eq!(names, ["SPOILER_card.txt", "b.txt"]);
    let frame = read_frame_of_type(&mut scene.client, "message.ephemeral").await;
    let shown = frame["message"]["attachments"].as_array().unwrap();
    assert_eq!(shown.len(), 2, "{frame}");
    let second = shown[1]["id"].as_str().unwrap().to_owned();

    let keep = json!({"attachments": [{"id": files[1]["id"]}]});
    let one = world.ok("PATCH", &original, keep).await;
    assert_eq!(one["attachments"].as_array().unwrap().len(), 1, "{one}");
    let member = world.app.member.token.clone();
    scene.release().await;
    assert_eq!(scene.as_person(&member).await.0, 404);
    assert!(!scene.is_stored().await);
    scene.file = second;
    assert_eq!(scene.as_person(&member).await, (200, "another".to_owned()));
    assert_ne!(scene.file, first);

    let text = scene
        .stage
        .world
        .ok("PATCH", &original, json!({"content": "x"}));
    assert_eq!(text.await["attachments"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_layout_takes_a_new_file_and_keeps_the_ones_it_shows() {
    let (stage, _, mut client, asked) = asked("private-file-layout").await;
    let shows = |names: &[&str]| -> Vec<Value> {
        let file = |name| json!({"type": 13, "file": {"url": format!("attachment://{name}")}});
        names.iter().map(file).collect()
    };
    let data = json!({"flags": PRIVATE | 1 << 15, "components": shows(&["SPOILER_card.txt"])});
    let files = [("files[0]", "SPOILER_card.txt", "your card")];
    let sent = answer(&stage, &asked, data, &files).await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    let first = read_frame_of_type(&mut client, "message.ephemeral").await["message"].clone();
    assert_eq!(first["attachments"][0]["spoiler"], true, "{first}");

    // The bot lists only the new file, since it never reads the other as an attachment.
    let original = format!("{}/messages/@original", stage.webhook(&asked));
    let edit = json!({"components": shows(&["card.txt", "b.txt"]), "attachments": [{"id": 0}]});
    let files = [("files[0]", "b.txt", "another")];
    let edited = stage.world.form(("PATCH", &original), edit, &files).await;
    assert_eq!(edited.status, 200, "{}", edited.body);
    let shown = &edited.body["components"];
    assert_eq!(
        (&shown[0]["name"], &shown[1]["name"]),
        (&json!("SPOILER_card.txt"), &json!("b.txt"))
    );
    assert!(shown[1]["file"]["url"].as_str().unwrap().contains("/cdn/"));
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await["message"].clone();
    assert_eq!(frame["attachments"].as_array().unwrap().len(), 2, "{frame}");
    assert_eq!(frame["layout"].as_array().unwrap().len(), 2, "{frame}");
}

#[tokio::test]
async fn a_promised_private_answer_may_bring_a_file() {
    let (stage, _, mut client, asked) = asked("private-file-later").await;
    stage
        .answer(&asked, json!({"type": 5, "data": {"flags": PRIVATE}}))
        .await;
    let original = format!("{}/messages/@original", stage.webhook(&asked));
    let files = [("files[0]", "song.txt", "la")];
    let sent = stage
        .world
        .form(("PATCH", &original), json!({}), &files)
        .await;
    assert_eq!(sent.status, 200, "{}", sent.body);
    let frame = read_frame_of_type(&mut client, "message.ephemeral").await;
    assert_eq!(frame["message"]["attachments"][0]["filename"], "song.txt");
}

#[tokio::test]
async fn whoever_loses_the_channel_loses_the_file() {
    let scene = scene("private-file-hidden").await;
    let world = &scene.stage.world;
    hide(world, &world.general_uuid).await;
    assert_eq!(scene.as_person(&world.app.member.token).await.0, 404);
}

#[tokio::test]
async fn what_was_uploaded_again_since_is_left_for_the_next_answer() {
    let scene = scene("private-file-again").await;
    let world = &scene.stage.world;
    let later = "UPDATE attachment_uploaders SET uploaded_at = uploaded_at + 60000";
    sqlx::query(later).execute(&world.app.pool).await.unwrap();
    world.call("DELETE", &scene.original(), Value::Null).await;
    scene.release().await;
    assert!(scene.is_stored().await);
}

/// Another answer says that it has the file before the server holds that answer.
#[tokio::test]
async fn what_was_kept_longer_since_is_left_for_the_next_answer() {
    let scene = scene("private-file-kept").await;
    let world = &scene.stage.world;
    let later = "UPDATE attachment_uploaders SET private_until = private_until + 1";
    sqlx::query(later).execute(&world.app.pool).await.unwrap();
    world.call("DELETE", &scene.original(), Value::Null).await;
    scene.release().await;
    assert!(scene.is_stored().await);
}

#[tokio::test]
async fn an_answer_that_is_changed_for_a_day_keeps_its_file() {
    let scene = scene("private-file-day").await;
    let world = &scene.stage.world;
    let old = "UPDATE attachments SET created_at = 1";
    sqlx::query(old).execute(&world.app.pool).await.unwrap();
    let change = json!({"content": "still here"});
    world.ok("PATCH", &scene.original(), change).await;
    world.app.store.sweep_orphaned_attachments().await.unwrap();
    assert!(scene.is_stored().await);
}

#[tokio::test]
async fn a_file_that_was_on_a_message_before_stays_there() {
    let (stage, state, _client, asked) = asked("private-file-before").await;
    let world = &stage.world;
    let path = format!("/channels/{}/messages", world.general);
    let files = [("files[0]", "card.txt", "your card")];
    let open = world.form(("POST", &path), json!({}), &files).await;
    assert_eq!(open.status, 200, "{}", open.body);
    let reply = answer(&stage, &asked, json!({"flags": PRIVATE}), &files).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    let too = "INSERT INTO attachment_uploaders (sha256, uploaded_by, uploaded_at)
        SELECT sha256, ?, 1 FROM attachments";
    let too = sqlx::query(too).bind(world.app.member.id);
    too.execute(&world.app.pool).await.unwrap();
    let original = format!("{}/messages/@original", stage.webhook(&asked));
    let gone = world.call("DELETE", &original, Value::Null).await;
    assert_eq!(gone.status, 204, "{}", gone.body);
    release_private_files(&state).await;
    let url = open.body["attachments"][0]["url"].as_str().unwrap();
    let address = &url[url.find("/cdn/").unwrap()..];
    let kept = fetch(world, address, None).await;
    assert_eq!(kept, (200, "your card".to_owned()));
    let own = "SELECT COUNT(*) FROM attachment_uploaders WHERE uploaded_by <> ?";
    let own = sqlx::query_scalar::<_, i64>(own).bind(world.app.member.id);
    let own = own.fetch_one(&world.app.pool).await.unwrap();
    assert_eq!(
        own, 1,
        "the bot may still post the file it has on a message"
    );
}

/// The app's own route for these messages, which a bot may use as well.
async fn native(world: &World, method: &str, path: &str, body: Value) -> (u16, Value) {
    let (status, said) = world.app.call(method, path, &world.bot, Some(body)).await;
    (status.as_u16(), said)
}

#[tokio::test]
async fn a_message_that_is_deleted_leaves_the_file_to_the_answer() {
    let scene = scene("private-file-left").await;
    let world = &scene.stage.world;
    let path = format!("/channels/{}/messages", world.general);
    let files = [("files[0]", "card.txt", "your card")];
    let open = world.form(("POST", &path), json!({}), &files).await;
    let one = format!("{path}/{}", open.body["id"].as_str().unwrap());
    let gone = world.call("DELETE", &one, Value::Null).await;
    assert_eq!(gone.status, 204, "{}", gone.body);
    let member = &world.app.member.token;
    let card = (200, "your card".to_owned());
    assert_eq!(scene.as_person(member).await, card);

    // Sent on a second answer, the file is this one's for good.
    let more = json!({"flags": PRIVATE});
    let path = scene.stage.webhook(&scene.asked);
    let second = world.form(("POST", &path), more, &files).await;
    assert_eq!(second.status, 200, "{}", second.body);
    let second = second.body["id"].as_str().unwrap();
    let gone = format!("{path}/messages/{second}");
    for gone in [scene.original(), gone] {
        scene.release().await;
        assert_eq!(scene.as_person(member).await, card);
        world.call("DELETE", &gone, Value::Null).await;
    }
    scene.release().await;
    assert!(!scene.is_stored().await, "nothing has it any more");
}

#[tokio::test]
async fn an_answer_that_ended_keeps_the_file_of_no_message() {
    let scene = scene("private-file-after").await;
    let world = &scene.stage.world;
    let path = format!("/channels/{}/messages", world.general);
    let files = [("files[0]", "card.txt", "your card")];
    let open = world.form(("POST", &path), json!({}), &files).await;
    let one = format!("{path}/{}", open.body["id"].as_str().unwrap());
    // The answer has the file from before the message, and is told again.
    let more = json!({"content": "more"});
    world.ok("PATCH", &scene.original(), more).await;
    world.call("DELETE", &scene.original(), Value::Null).await;
    scene.release().await;
    assert!(scene.is_stored().await, "the message has it");
    world.call("DELETE", &one, Value::Null).await;
    assert!(!scene.is_stored().await);
}

#[tokio::test]
async fn either_channel_that_shows_the_file_will_do() {
    let mut scene = scene("private-file-two").await;
    let first = scene.stage.world.general_uuid.clone();
    let second = scene.stage.world.app.create_channel("second").await;
    scene.stage.world.general_uuid = second.clone();
    scene.stage.world.general = number(&second);
    let asked = scene.stage.run(json!([]), None).await;
    let files = [("files[0]", "same.txt", "your card")];
    let reply = answer(&scene.stage, &asked, json!({"flags": PRIVATE}), &files).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    let world = &scene.stage.world;
    let member = &world.app.member.token;
    hide(world, &first).await;
    assert_eq!(scene.as_person(member).await.0, 200);
    hide(world, &second).await;
    assert_eq!(scene.as_person(member).await.0, 404);
}

#[tokio::test]
async fn an_old_upload_lasts_as_long_as_the_answer_and_an_edit_needs_the_right_to_attach() {
    let (stage, _state, _client, _asked) = asked("private-file-old").await;
    let world = &stage.world;
    let store = &world.app.store;
    let bot = Some(UserId(world.bot_uuid.parse().unwrap()));
    for sha256 in [[7; 32], [8; 32]] {
        let kept = store.store_attachment(&sha256, 3, "text/plain", "a.txt", bot);
        kept.await.unwrap();
    }
    let post = format!("/channels/{}/messages", world.general_uuid);
    let anchor = uuid::Uuid::now_v7();
    let body = json!({"id": anchor, "content": "@helper hi"});
    world
        .native(&world.app.member.token, "POST", &post, body)
        .await;
    let old = "UPDATE attachments SET created_at = 1";
    sqlx::query(old).execute(&world.app.pool).await.unwrap();

    let path = format!("/channels/{}/ephemeral-messages", world.general_uuid);
    let files = |bytes: &[&str]| bytes.iter().map(|byte| byte.repeat(32)).collect::<Vec<_>>();
    let body = json!({"in_reply_to_id": anchor, "content": "x", "attachment_ids": files(&["07"])});
    let (status, sent) = native(world, "POST", &path, body).await;
    assert_eq!(status, 200, "{sent}");
    let swept = store.sweep_orphaned_attachments().await.unwrap();
    assert_eq!(swept, files(&["08"]), "not the one the answer has");

    let sha256 = [8; 32];
    let kept = store.store_attachment(&sha256, 3, "text/plain", "a.txt", bot);
    kept.await.unwrap();
    let one = format!("{path}/{}", sent["id"].as_str().unwrap());
    let both = json!({"content": "x", "attachment_ids": files(&["07", "08"])});
    deny(world, &world.general_uuid, Permissions::ATTACH_FILES).await;
    assert_eq!(native(world, "PUT", &one, both.clone()).await.0, 403);
    let same = json!({"content": "y", "attachment_ids": files(&["07"])});
    assert_eq!(native(world, "PUT", &one, same).await.0, 200);
}
