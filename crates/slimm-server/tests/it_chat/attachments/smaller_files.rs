// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making the stored files smaller: what a check says, what the pass does to files that messages
//! share, and that everything still opens (decision 0180).

use std::time::{Duration, Instant};

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use slimm_server::data_key::DataKey;
use slimm_server::ids::UserId;
use slimm_server::media::sealed_blob::BlobKeys;
use slimm_server::media::{Media, MemoryBudget, Sealing, to_hex};
use slimm_server::permissions::Permissions;
use slimm_server::smaller::VideoTranscoder;
use slimm_server::store::Store;
use sqlx::SqlitePool;
use tower::ServiceExt;
use uuid::Uuid;

use super::compression::{noisy_photo, phone_photo, png_of, screenshot};
use crate::attachments::fixtures::*;

const PAGE: &str = "/space/storage/smaller";

pub(super) struct Rig {
    pub store: Store,
    pub pool: SqlitePool,
    pub media: Media,
    pub transcoder: VideoTranscoder,
    pub app: Router,
    pub admin: String,
    pub channel: String,
    _guard: crate::support::TestDbGuard,
}

pub(super) fn plain(store: &Store) -> Media {
    Media::for_tests().with_ledger(store.blob_ledger())
}

pub(super) fn sealed(store: &Store) -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([5u8; 32])));
    sealing.set_enabled(true);
    Media::for_tests()
        .with_sealing(sealing)
        .with_ledger(store.blob_ledger())
}

/// A picture that is its own, and gets a good deal smaller.
pub(super) fn picture(number: u32) -> Vec<u8> {
    png_of(&noisy_photo(200 + number, 150))
}

impl Rig {
    pub async fn new(media: impl FnOnce(&Store) -> Media) -> Self {
        Self::beside(VideoTranscoder::new(None), media).await
    }

    pub async fn beside(transcoder: VideoTranscoder, media: impl FnOnce(&Store) -> Media) -> Self {
        let (store, pool, guard) = new_store_and_pool().await;
        let (admin, _) = register(&store, "root").await;
        let media = media(&store);
        let app = crate::support::app::builder(store.clone())
            .media(media.clone())
            .video_transcoder(transcoder.clone())
            .router();
        let channel = crate::support::app::general_channel_id(&store).await;
        Self {
            store,
            pool,
            media,
            transcoder,
            app,
            admin,
            channel,
            _guard: guard,
        }
    }

    pub async fn ask(
        &self,
        token: &str,
        method: &str,
        path: &str,
        body: Value,
    ) -> (StatusCode, Value) {
        let request = request_json(method, path, token, body);
        let response = self.app.clone().oneshot(request).await.unwrap();
        let status = response.status();
        (
            status,
            crate::support::app::json_body_or_null(response).await,
        )
    }

    pub async fn state(&self) -> Value {
        let (status, said) = self.ask(&self.admin, "GET", PAGE, Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{said}");
        said
    }

    pub async fn post(&self, what: &str, body: Value) -> (StatusCode, Value) {
        self.ask(&self.admin, "POST", &format!("{PAGE}/{what}"), body)
            .await
    }

    /// Asks the database, since somebody who asked this often over HTTP would be told to wait.
    pub async fn until(&self, state: &str) -> Value {
        let began = Instant::now();
        while json!(self.store.smaller_pass().await.unwrap().unwrap().state) != state {
            assert!(
                began.elapsed() < Duration::from_secs(60),
                "waits for {state}"
            );
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        self.state().await
    }

    pub async fn check(&self, scope: &str) -> Value {
        let (status, said) = self.post("check", json!({ "scope": scope })).await;
        assert_eq!(status, StatusCode::ACCEPTED, "{said}");
        self.until("checked").await
    }

    /// Starts what the page shows, or goes on with it.
    pub async fn start(&self) {
        let turn = self.state().await["turn"].clone();
        let (status, said) = self.post("start", json!({ "turn": turn })).await;
        assert_eq!(status, StatusCode::ACCEPTED, "{said}");
    }

    pub async fn make_smaller(&self) -> Value {
        self.check("all").await;
        self.start().await;
        self.until("done").await
    }

    pub async fn upload(&self, filename: &str, bytes: &[u8]) -> String {
        let made = upload(&self.app, &self.admin, filename, bytes.to_vec()).await;
        made["id"].as_str().unwrap().to_owned()
    }

    /// Stores a picture as an upload would, but as often as a test likes.
    pub async fn put(&self, bytes: &[u8]) -> String {
        let sha256 = Sha256::digest(bytes).to_vec();
        let id = to_hex(&sha256);
        self.media
            .write_attachment(&id, bytes.to_vec())
            .await
            .unwrap();
        let size = bytes.len() as i64;
        let row = self
            .store
            .store_attachment(&sha256, size, "image/png", "a.png", None);
        row.await.unwrap();
        id
    }

    /// The whole answer to a download: name, type and bytes.
    pub async fn fetch(&self, id: &str) -> (String, String, Vec<u8>) {
        let request = request_plain("GET", &format!("/attachments/{id}"), &self.admin);
        let response = self.app.clone().oneshot(request).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK, "{id}");
        let header = |name| response.headers()[name].to_str().unwrap().to_owned();
        let (name, kind) = (header("content-disposition"), header("content-type"));
        let body = axum::body::to_bytes(response.into_body(), usize::MAX);
        (name, kind, body.await.unwrap().to_vec())
    }

    pub async fn try_fetch(&self, id: &str) -> StatusCode {
        let request = request_plain("GET", &format!("/attachments/{id}"), &self.admin);
        self.app.clone().oneshot(request).await.unwrap().status()
    }

    /// How long a file is, read to its end as a download does.
    pub async fn stored_bytes(&self, id: &str) -> usize {
        self.media.read_attachment(id).await.unwrap().len()
    }

    pub async fn send(&self, body: Value) -> String {
        let id = Uuid::now_v7().to_string();
        let mut body = body;
        (body["id"], body["content"]) = (json!(id), json!("look"));
        let path = format!("/channels/{}/messages", self.channel);
        let (status, said) = self.ask(&self.admin, "POST", &path, body).await;
        assert_eq!(status, StatusCode::OK, "{said}");
        id
    }

    pub async fn file_of(&self, message: &str) -> Value {
        let path = format!("/channels/{}/messages", self.channel);
        let (_, list) = self.ask(&self.admin, "GET", &path, Value::Null).await;
        let all = list
            .as_array()
            .or_else(|| list["messages"].as_array())
            .unwrap();
        let message = all.iter().find(|it| it["id"] == message).unwrap();
        message["attachments"][0].clone()
    }

    pub fn files(&self) -> Vec<String> {
        let dir = std::fs::read_dir(self.media.volume_dir()).unwrap();
        let mut names: Vec<String> = dir
            .map(|it| it.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        names
    }

    pub async fn seen(&self) -> i64 {
        let seen = sqlx::query_scalar("SELECT COUNT(*) FROM attachments WHERE looked_at > 0");
        seen.fetch_one(&self.pool).await.unwrap()
    }
}

#[tokio::test]
async fn a_check_says_what_would_be_saved_and_changes_nothing() {
    for media in [plain, sealed] {
        let rig = Rig::new(media).await;
        assert_eq!(rig.state().await["state"], Value::Null);
        let photo = picture(1);
        let id = rig.upload("a.png", &photo).await;
        rig.upload("words.txt", b"plain words").await;
        let before = rig.files();
        let said = rig.check("all").await;
        let found = &said["found"];
        assert_eq!(found["pictures"], json!({"files": 1, "bytes": photo.len()}));
        assert_eq!(found["others"]["files"], 1);
        assert_eq!(found["tried"], 1);
        assert_eq!(
            found["saves_from"], found["saves_to"],
            "all of them were tried"
        );
        assert!(found["saves_from"].as_i64().unwrap() > photo.len() as i64 / 10);
        assert_eq!(found["is_worth_it"], false, "a few kilobytes are not");
        assert_eq!((rig.files(), rig.seen().await), (before, 0));
        assert_eq!(rig.fetch(&id).await.2, photo);
    }
}

#[tokio::test]
async fn every_message_that_shares_a_file_keeps_it_and_it_is_smaller() {
    for media in [plain, sealed] {
        let rig = Rig::new(media).await;
        let photo = picture(1);
        let id = rig.upload("holiday.png", &photo).await;
        let first = rig.send(json!({ "attachment_ids": [id] })).await;
        let second = rig.send(json!({ "attachment_ids": [id] })).await;
        let forward = json!({ "attachment_ids": [id], "forwarded_from_id": first });
        let forward = rig.send(forward).await;

        let said = rig.make_smaller().await;
        assert_eq!((&said["made"], &said["looked"]), (&json!(1), &json!(1)));
        let (name, kind, bytes) = rig.fetch(&id).await;
        assert_eq!(kind, "image/jpeg");
        assert!(name.contains("holiday.jpg"), "{name}");
        assert!(bytes.len() * 10 <= photo.len() * 9);
        assert_eq!(said["saved_bytes"], json!(photo.len() - bytes.len()));
        for message in [first, second, forward] {
            let file = rig.file_of(&message).await;
            assert_eq!(file["id"], json!(id));
            assert_eq!(file["size"], json!(bytes.len()));
            assert_eq!(file["content_type"], "image/jpeg");
        }
        assert_eq!(rig.files().len(), 1, "what it replaced is gone");
    }
}

#[tokio::test]
async fn the_same_upload_again_keeps_the_smaller_file() {
    for media in [plain, sealed] {
        let rig = Rig::new(media).await;
        let photo = picture(1);
        let id = rig.upload("a.png", &photo).await;
        rig.make_smaller().await;
        let small = rig.fetch(&id).await.2;
        let before = rig.files();
        let again = upload(&rig.app, &rig.admin, "again.png", photo.clone()).await;
        assert_eq!(again["id"], json!(id));
        assert_eq!(again["size"], json!(small.len()));
        assert_eq!(again["content_type"], "image/jpeg");
        assert_eq!((rig.files(), rig.fetch(&id).await.2), (before, small));
    }
}

#[tokio::test]
async fn what_gets_no_smaller_or_is_broken_stays_and_is_not_looked_at_again() {
    let rig = Rig::new(plain).await;
    let mut small = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut small, 60)
        .encode_image(&noisy_photo(300, 200))
        .unwrap();
    let mut broken = phone_photo();
    broken.truncate(broken.len() / 2);
    let mut ids = Vec::new();
    for bytes in [small, broken, png_of(&screenshot())[..300].to_vec()] {
        ids.push((rig.upload("a.jpg", &bytes).await, bytes));
    }
    let said = rig.make_smaller().await;
    assert_eq!((&said["made"], &said["looked"]), (&json!(0), &json!(3)));
    assert_eq!(said["saved_bytes"], 0);
    for (id, bytes) in ids {
        assert_eq!(rig.fetch(&id).await.2, bytes);
    }
    assert_eq!(rig.seen().await, 3);
    let said = rig.make_smaller().await;
    assert_eq!(said["total"], 0, "nothing is left to look at");
}

#[tokio::test]
async fn a_kept_original_goes_and_the_copy_beside_it_is_not_made_twice() {
    let rig = Rig::new(plain).await;
    let on = json!({"enabled": true, "keep_original": true});
    let path = "/space/media-compression";
    let (status, _) = rig.ask(&rig.admin, "PATCH", path, on).await;
    assert_eq!(status, StatusCode::OK);
    let photo = phone_photo();
    let id = rig.upload("a.jpg", &photo).await;
    let (copy, before) = (rig.fetch(&id).await.2, rig.files());
    assert_eq!(before.len(), 2);
    let said = rig.check("all").await;
    assert_eq!(said["found"]["originals"]["files"], 1);
    assert_eq!(said["found"]["tried"], 0, "it was compressed when it came");
    let said = rig.make_smaller().await;
    assert_eq!(said["made"], 1);
    assert_eq!(rig.fetch(&id).await.2, copy);
    assert_eq!(rig.files(), std::slice::from_ref(&id));
    let kept: i64 = sqlx::query_scalar("SELECT original_size FROM attachments")
        .fetch_one(&rig.pool)
        .await
        .unwrap();
    assert_eq!(kept, 0);
    // The original is stored without its position, so it may be some bytes shorter than sent.
    let (sent, saved) = (photo.len() as i64, said["saved_bytes"].as_i64().unwrap());
    assert!(saved <= sent && saved > sent - 200, "{saved} of {sent}");
}

#[tokio::test]
async fn a_pause_in_the_middle_leaves_every_file_whole_and_it_goes_on_from_there() {
    let rig = Rig::new(sealed).await;
    let mut files = Vec::new();
    for number in 0..12 {
        let bytes = picture(number);
        files.push((rig.put(&bytes).await, bytes.len()));
    }
    rig.check("all").await;
    rig.start().await;
    while rig.store.smaller_pass().await.unwrap().unwrap().made < 3 {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    let (status, said) = rig.post("pause", json!({})).await;
    assert_eq!((status, &said["state"]), (StatusCode::OK, &json!("paused")));
    // The picture it was at may still be finished.
    tokio::time::sleep(Duration::from_millis(500)).await;
    let paused = rig.state().await;
    let made = paused["made"].as_i64().unwrap();
    assert!((3..12).contains(&made), "{paused}");
    let mut smaller = 0;
    for (id, sent) in &files {
        smaller += i64::from(rig.stored_bytes(id).await < *sent);
    }
    assert_eq!(smaller, made);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(rig.state().await, paused, "nothing goes on");
    assert_eq!(rig.post("pause", json!({})).await.0, StatusCode::CONFLICT);

    rig.start().await;
    let said = rig.until("done").await;
    assert_eq!((&said["made"], &said["looked"]), (&json!(12), &json!(12)));
    let mut saved = 0;
    for (id, sent) in &files {
        saved += sent - rig.stored_bytes(id).await;
    }
    assert_eq!(said["saved_bytes"], json!(saved));
}

#[tokio::test]
async fn a_picture_too_large_for_the_memory_stays_and_is_looked_at_by_a_later_pass() {
    let small = |store: &Store| {
        let budget = MemoryBudget::new(20 * 1024 * 1024, Duration::from_millis(50));
        plain(store).with_memory_budget(budget)
    };
    let rig = Rig::new(small).await;
    let photo = picture(1);
    let id = rig.upload("a.png", &photo).await;
    let said = rig.make_smaller().await;
    assert_eq!((&said["made"], &said["looked"]), (&json!(0), &json!(1)));
    assert_eq!(rig.fetch(&id).await.2, photo);
    assert_eq!(rig.seen().await, 0);
}

#[tokio::test]
async fn a_check_promises_what_the_pass_then_saves_for_very_wide_pictures() {
    let rig = Rig::new(plain).await;
    rig.put(&png_of(&noisy_photo(4300, 200))).await;
    let drawn = image::RgbImage::from_fn(4200, 2200, |x, y| {
        image::Rgb([if (x / 9 + y / 7) % 5 == 0 { 30 } else { 250 }; 3])
    });
    rig.put(&png_of(&drawn)).await;
    let said = rig.check("all").await;
    rig.start().await;
    let done = rig.until("done").await;
    assert_eq!(done["made"], 2);
    assert_eq!(said["found"]["saves_from"], done["saved_bytes"]);
}

#[tokio::test]
async fn checking_needs_manage_server_and_taking_originals_away_an_administrator() {
    let rig = Rig::new(plain).await;
    rig.upload("a.png", &picture(1)).await;
    let person = |name: &'static str, rights: Permissions| {
        let (store, pool) = (rig.store.clone(), rig.pool.clone());
        async move {
            let (token, id): (String, UserId) = register(&store, name).await;
            let role = store.create_role(name, rights, false).await.unwrap();
            sqlx::query("INSERT INTO member_roles (user_id, role_id) VALUES (?, ?)")
                .bind(id)
                .bind(role)
                .execute(&pool)
                .await
                .unwrap();
            token
        }
    };
    let member = person("member", Permissions::SEND_MESSAGES).await;
    let manager = person("manager", Permissions::MANAGE_SERVER).await;
    let path = |what: &str| format!("{PAGE}{what}");
    let all = || json!({"scope": "all", "turn": 1});
    for (method, what) in [
        ("GET", ""),
        ("POST", "/check"),
        ("POST", "/start"),
        ("POST", "/pause"),
    ] {
        let (status, _) = rig.ask(&member, method, &path(what), all()).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{method} {what}");
    }
    let (status, _) = rig.ask(&rig.admin, "POST", &path("/start"), all()).await;
    assert_eq!(status, StatusCode::CONFLICT, "nothing was checked");
    let (status, _) = rig.ask(&manager, "POST", &path("/check"), all()).await;
    assert_eq!(status, StatusCode::ACCEPTED);
    rig.until("checked").await;
    let (status, _) = rig.ask(&manager, "POST", &path("/start"), all()).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    let logged = "SELECT COUNT(*) FROM admin_audit_log WHERE action = 'space.smaller_files_start'";
    let logged = async || {
        sqlx::query_scalar::<_, i64>(logged)
            .fetch_one(&rig.pool)
            .await
            .unwrap()
    };
    assert_eq!(logged().await, 0);
    rig.start().await;
    rig.until("done").await;
    assert_eq!(logged().await, 1);
}

#[tokio::test]
async fn it_says_what_it_waits_for_and_touches_nothing_meanwhile() {
    let rig = Rig::new(plain).await;
    let id = rig.upload("a.png", &picture(1)).await;
    rig.check("all").await;
    sqlx::query(
        "INSERT INTO data_exports (id, user_id, kind, status, created_at)
         SELECT randomblob(16), id, 'space', 'running', 1 FROM users LIMIT 1",
    )
    .execute(&rig.pool)
    .await
    .unwrap();
    rig.start().await;
    tokio::time::sleep(Duration::from_millis(400)).await;
    let said = rig.state().await;
    assert_eq!(
        (&said["state"], &said["waiting_for"]),
        (&json!("running"), &json!("export"))
    );
    assert_eq!(
        (&said["looked"], rig.fetch(&id).await.1),
        (&json!(0), "image/png".into())
    );
}
