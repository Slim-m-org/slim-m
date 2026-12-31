// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /threads/unread`: which threads light up under their channel, and for whom.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::auth::Auth;
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{json_body, request_authed as request};

struct World {
    app: Router,
    store: Store,
    _guard: support::TestDbGuard,
}

async fn world(name: &str) -> World {
    let (path, guard) = support::TestDbGuard::new(name);
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let store = Store::new(db::connect(&config).await.expect("connect + migrate"));
    let auth = Auth::new(2).expect("auth service");
    let app = support::app::builder(store.clone()).auth(auth).router();
    World {
        app,
        store,
        _guard: guard,
    }
}

impl World {
    async fn register(&self, username: &str) -> String {
        let account = self
            .store
            .create_account(username, username, "not-a-real-hash")
            .await
            .unwrap();
        self.store.bootstrap_deployment(account.id).await.unwrap();
        let session = self.store.open_session(account.id, "cli").await.unwrap();
        session.access_token
    }

    async fn call(&self, method: &str, uri: &str, token: &str, body: Option<Value>) -> Value {
        let response = self
            .app
            .clone()
            .oneshot(request(method, uri, token, body))
            .await
            .unwrap();
        assert!(response.status().is_success(), "{method} {uri}");
        if response.status() == StatusCode::NO_CONTENT {
            return Value::Null;
        }
        json_body(response).await
    }

    async fn send(&self, channel: &str, token: &str, content: &str) -> String {
        let body = json!({ "id": Uuid::now_v7().to_string(), "content": content });
        let uri = format!("/channels/{channel}/messages");
        let sent = self.call("POST", &uri, token, Some(body)).await;
        sent["id"].as_str().unwrap().to_owned()
    }

    async fn thread(&self, channel: &str, parent: &str, token: &str) -> String {
        let uri = format!("/channels/{channel}/messages/{parent}/thread");
        let opened = self.call("POST", &uri, token, None).await;
        opened["id"].as_str().unwrap().to_owned()
    }

    async fn unread(&self, token: &str) -> Vec<Value> {
        let answer = self.call("GET", "/threads/unread", token, None).await;
        answer.as_array().unwrap().clone()
    }

    async fn general(&self) -> String {
        self.store.list_channels().await.unwrap()[0].id.to_string()
    }
}

#[tokio::test]
async fn a_reply_lights_the_thread_for_its_people_only_until_it_is_read() {
    let w = world("slimm-unread-threads").await;
    let author = w.register("author").await;
    let replier = w.register("replier").await;
    let bystander = w.register("bystander").await;
    let channel = w.general().await;
    let parent = w.send(&channel, &author, "release notes").await;
    let thread = w.thread(&channel, &parent, &replier).await;
    let first = w.send(&thread, &replier, "one").await;
    w.send(&thread, &replier, "two").await;

    let rows = w.unread(&author).await;
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0]["id"], thread.as_str());
    assert_eq!(rows[0]["parent_channel_id"], channel.as_str());
    assert_eq!(rows[0]["parent_content"], "release notes");
    assert_eq!(rows[0]["unread_count"], 2);
    assert_eq!(rows[0]["mention_count"], 2);
    assert_eq!(rows[0]["first_unread_message_id"], first.as_str());
    assert!(w.unread(&replier).await.is_empty(), "own replies are read");
    assert!(w.unread(&bystander).await.is_empty(), "not in the thread");

    let mark = json!({ "channel_ids": [thread] });
    w.call("POST", "/read-states/read", &author, Some(mark))
        .await;
    assert!(w.unread(&author).await.is_empty());
}

#[tokio::test]
async fn a_mention_is_enough_and_a_hidden_channel_says_nothing() {
    let w = world("slimm-unread-threads-hidden").await;
    let admin = w.register("admin").await;
    let outsider = w.register("outsider").await;
    let channel = w.general().await;
    let parent = w.send(&channel, &admin, "root").await;
    let thread = w.thread(&channel, &parent, &admin).await;
    w.send(&thread, &admin, "@outsider look").await;

    assert_eq!(w.unread(&outsider).await.len(), 1);

    let roles = w.store.list_roles().await.unwrap();
    let everyone = roles.iter().find(|role| role.is_everyone).unwrap().id;
    let hidden = ChannelId(Uuid::parse_str(&channel).unwrap());
    w.store
        .set_role_overwrite(
            hidden,
            everyone,
            Permissions::NONE,
            Permissions::VIEW_CHANNEL,
        )
        .await
        .unwrap();
    assert!(w.unread(&outsider).await.is_empty());
}

#[tokio::test]
async fn deletions_blocks_and_leaving_take_a_thread_off_the_list() {
    let w = world("slimm-unread-threads-gone").await;
    let author = w.register("author").await;
    let replier = w.register("replier").await;
    let channel = w.general().await;
    let parent = w.send(&channel, &author, "root").await;
    let thread = w.thread(&channel, &parent, &replier).await;
    let first = w.send(&thread, &replier, "one").await;
    let second = w.send(&thread, &replier, "two").await;

    let gone = format!("/channels/{thread}/messages/{first}");
    w.call("DELETE", &gone, &replier, None).await;
    let rows = w.unread(&author).await;
    assert_eq!(rows[0]["unread_count"], 1);
    assert_eq!(rows[0]["first_unread_message_id"], second.as_str());

    let me = w.call("GET", "/me", &replier, None).await;
    let block = format!("/blocks/{}", me["id"].as_str().unwrap());
    w.call("POST", &block, &author, None).await;
    assert!(
        w.unread(&author).await.is_empty(),
        "replies by a blocked person"
    );
    w.call("DELETE", &block, &author, None).await;
    assert_eq!(w.unread(&author).await.len(), 1);

    let root = format!("/channels/{channel}/messages/{parent}");
    w.call("DELETE", &root, &author, None).await;
    assert!(w.unread(&author).await.is_empty(), "the parent is deleted");
}

#[tokio::test]
async fn a_private_thread_is_never_listed() {
    let w = world("slimm-unread-threads-private").await;
    let admin = w.register("admin").await;
    let member = w.register("member").await;
    let channel = w.general().await;
    let id = Uuid::now_v7().to_string();
    let body = json!({ "id": id, "name": "quiet" });
    let uri = format!("/channels/{channel}/private-threads");
    w.call("POST", &uri, &admin, Some(body)).await;
    w.send(&id, &admin, "@member look").await;
    assert!(w.unread(&member).await.is_empty());
    assert!(w.unread(&admin).await.is_empty());
}

#[tokio::test]
async fn someone_who_left_hears_of_it_again_only_by_name() {
    let w = world("slimm-unread-threads-left").await;
    let author = w.register("author").await;
    let member = w.register("member").await;
    let channel = w.general().await;
    let parent = w.send(&channel, &author, "root").await;
    let thread = w.thread(&channel, &parent, &author).await;
    w.send(&thread, &member, "in").await;
    let me = w.call("GET", "/me", &member, None).await;
    let leave = format!(
        "/channels/{thread}/thread-members/{}",
        me["id"].as_str().unwrap()
    );
    w.call("DELETE", &leave, &member, None).await;

    w.send(&thread, &author, "still going").await;
    assert!(w.unread(&member).await.is_empty());
    w.send(&thread, &author, "@member back please").await;
    assert_eq!(w.unread(&member).await.len(), 1);
}
