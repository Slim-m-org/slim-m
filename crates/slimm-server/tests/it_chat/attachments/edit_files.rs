// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot changes the files of its own message through the native edit route.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::media::Media;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::fixtures::{media_for_test, upload};
use crate::support::app::TestApp;

struct Rig {
    app: TestApp,
    media: Media,
    channel: String,
    bot: String,
}

impl Rig {
    async fn start(name: &str) -> Self {
        let media = media_for_test();
        let held = media.clone();
        let app = TestApp::start_with(name, |state| state.media(held)).await;
        let rights = Permissions::VIEW_CHANNEL
            .union(Permissions::SEND_MESSAGES)
            .union(Permissions::ATTACH_FILES);
        let body = json!({"username": "helper", "permissions": rights.bits()});
        let made = app
            .call("POST", "/bots", &app.admin.token, Some(body))
            .await;
        let bot = made.1["token"].as_str().unwrap().to_owned();
        let channel = app.general_channel().await;
        Self {
            app,
            media,
            channel,
            bot,
        }
    }

    async fn file(&self, token: &str, text: &str) -> String {
        let made = upload(&self.app.router, token, "a.txt", text.as_bytes().to_vec()).await;
        made["id"].as_str().unwrap().to_owned()
    }

    async fn sent(&self, token: &str, files: &[&String]) -> String {
        let id = Uuid::now_v7().to_string();
        let body = json!({"id": id, "content": "words", "attachment_ids": files});
        let path = format!("/channels/{}/messages", self.channel);
        let (status, said) = self.app.call("POST", &path, token, Some(body)).await;
        assert_eq!(status, StatusCode::OK, "{said}");
        id
    }

    async fn edit(&self, token: &str, id: &str, files: &[&String]) -> StatusCode {
        let path = format!("/channels/{}/messages/{id}", self.channel);
        let body = json!({"content": "words", "attachment_ids": files});
        self.app.call("PATCH", &path, token, Some(body)).await.0
    }

    async fn files_of(&self, id: &str) -> Vec<String> {
        let path = format!("/channels/{}/messages/{id}", self.channel);
        let read = self.app.call("GET", &path, &self.app.member.token, None);
        let (_, message) = read.await;
        let files = message["attachments"].as_array().unwrap().iter();
        files
            .map(|file: &Value| file["id"].as_str().unwrap().to_owned())
            .collect()
    }

    fn is_on_disk(&self, file: &str) -> bool {
        self.media.open_attachment_sync(file).is_ok()
    }
}

#[tokio::test]
async fn a_dropped_file_is_gone_and_a_kept_one_keeps_its_place_in_the_new_order() {
    let rig = Rig::start("slimm-edit-files").await;
    let (a, b) = (rig.file(&rig.bot, "a").await, rig.file(&rig.bot, "b").await);
    let id = rig.sent(&rig.bot, &[&a, &b]).await;
    let c = rig.file(&rig.bot, "c").await;
    assert_eq!(rig.edit(&rig.bot, &id, &[&c, &b]).await, StatusCode::OK);
    assert_eq!(rig.files_of(&id).await, [c, b.clone()]);
    let path = format!("/attachments/{a}");
    let read = rig.app.call("GET", &path, &rig.bot, None).await;
    assert_eq!(read.0, StatusCode::NOT_FOUND);
    assert!(rig.is_on_disk(&b) && !rig.is_on_disk(&a));
}

#[tokio::test]
async fn a_file_another_message_has_outlives_the_edit() {
    let rig = Rig::start("slimm-edit-files-shared").await;
    let a = rig.file(&rig.bot, "a").await;
    let (id, other) = (
        rig.sent(&rig.bot, &[&a]).await,
        rig.sent(&rig.bot, &[&a]).await,
    );
    assert_eq!(rig.edit(&rig.bot, &id, &[]).await, StatusCode::OK);
    assert_eq!(rig.files_of(&id).await, [""; 0]);
    assert_eq!(rig.files_of(&other).await, std::slice::from_ref(&a));
    assert!(rig.is_on_disk(&a));
}

#[tokio::test]
async fn a_bot_cannot_add_a_file_it_was_never_shown() {
    let rig = Rig::start("slimm-edit-files-foreign").await;
    let secret = rig.file(&rig.app.member.token, "not sent yet").await;
    let id = rig.sent(&rig.bot, &[]).await;
    let refused = rig.edit(&rig.bot, &id, &[&secret]).await;
    assert_eq!(refused, StatusCode::BAD_REQUEST);
    assert_eq!(rig.files_of(&id).await, [""; 0]);
}

#[tokio::test]
async fn a_bot_that_may_not_send_files_keeps_those_it_has_and_adds_none() {
    let rig = Rig::start("slimm-edit-files-right").await;
    let (a, b) = (rig.file(&rig.bot, "a").await, rig.file(&rig.bot, "b").await);
    let id = rig.sent(&rig.bot, &[&a, &b]).await;
    let member = rig.app.member.token.clone();
    let shown = rig.file(&member, "c").await;
    rig.sent(&member, &[&shown]).await;

    let everyone = rig.app.store.everyone_role_id().await.unwrap().unwrap();
    let path = format!("/channels/{}/overwrites/role/{everyone}", rig.channel);
    let body = json!({"allow": 0, "deny": Permissions::ATTACH_FILES.bits()});
    let admin = &rig.app.admin.token;
    let denied = rig.app.call("PUT", &path, admin, Some(body)).await;
    assert!(denied.0.is_success(), "{denied:?}");

    let more = rig.edit(&rig.bot, &id, &[&a, &b, &shown]).await;
    assert_eq!(more, StatusCode::FORBIDDEN);
    assert_eq!(rig.edit(&rig.bot, &id, &[&b]).await, StatusCode::OK);
    assert_eq!(rig.files_of(&id).await, [b]);
}

#[tokio::test]
async fn a_persons_edit_leaves_the_files_alone() {
    let rig = Rig::start("slimm-edit-files-person").await;
    let token = rig.app.member.token.clone();
    let a = rig.file(&token, "a").await;
    let id = rig.sent(&token, &[&a]).await;
    assert_eq!(rig.edit(&token, &id, &[]).await, StatusCode::OK);
    assert_eq!(rig.files_of(&id).await, [a]);
}
