// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot may say where it answers; its commands are then listed only there.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{NewMessage, Store};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{
    app, json_body_or_null as json_body, register_id_token as register, request_authed as request,
};

struct World {
    store: Store,
    pool: sqlx::SqlitePool,
    router: Router,
    admin: UserId,
    token: String,
    general: ChannelId,
    other: ChannelId,
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, pool, guard) = support::new_store_with_pool("slimm-botcmds-channels").await;
    let (admin, token) = register(&store, "root").await;
    let listed = store.list_channels().await.unwrap();
    let general = listed.iter().find(|c| c.name == "general").unwrap().id;
    let other = store.create_channel("requests", "text").await.unwrap().id;
    World {
        router: app(store.clone()),
        store,
        pool,
        admin,
        token,
        general,
        other,
        _guard: guard,
    }
}

impl World {
    async fn bot(&self, name: &str) -> (UserId, String) {
        let made = self
            .store
            .create_bot(name, name, Permissions::NONE, self.admin)
            .await
            .unwrap();
        (made.bot.user_id, made.token)
    }

    async fn put(&self, token: &str, channels: Value) -> StatusCode {
        let body = json!({
            "prefix": "!",
            "commands": [{ "name": "request", "description": "ask for a title" }],
            "channels": channels,
        });
        let call = request("PUT", "/bots/commands", token, Some(body));
        self.router.clone().oneshot(call).await.unwrap().status()
    }

    async fn offered(&self, channel: ChannelId) -> Vec<String> {
        let path = format!("/channels/{channel}/bot-commands");
        let call = request("GET", &path, &self.token, None);
        let response = self.router.clone().oneshot(call).await.unwrap();
        let listed = json_body(response).await;
        let names = listed.as_array().unwrap().iter();
        names
            .map(|c| c["bot_username"].as_str().unwrap().to_owned())
            .collect()
    }
}

#[tokio::test]
async fn commands_are_listed_only_where_the_bot_answers_and_in_its_threads() {
    let w = world().await;
    let (_, bot) = w.bot("seerr").await;
    assert_eq!(
        w.put(&bot, json!([w.other.to_string()])).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(w.offered(w.general).await, Vec::<String>::new());
    assert_eq!(w.offered(w.other).await, ["seerr"]);

    let root = NewMessage::plain(w.other, w.admin, MessageId::generate(), "a film");
    let root = w.store.send_message(root).await.unwrap().message.id;
    let thread = w.store.open_thread(w.other, root).await.unwrap().channel;
    assert_eq!(w.offered(thread.id).await, ["seerr"]);

    assert_eq!(w.put(&bot, Value::Null).await, StatusCode::NO_CONTENT);
    assert_eq!(w.offered(w.general).await, ["seerr"]);
}

#[tokio::test]
async fn the_private_chat_with_the_bot_always_lists_its_commands() {
    let w = world().await;
    let (bot_id, bot) = w.bot("seerr").await;
    assert_eq!(w.put(&bot, json!([])).await, StatusCode::NO_CONTENT);
    let dm = w.store.open_dm(w.admin, bot_id).await.unwrap();
    assert_eq!(w.offered(dm.id).await, ["seerr"]);
    assert_eq!(w.offered(w.general).await, Vec::<String>::new());
}

#[tokio::test]
async fn the_private_chat_leaves_out_a_command_marked_not_for_it() {
    let w = world().await;
    let (bot_id, bot) = w.bot("seerr").await;
    let body = json!({
        "prefix": "!",
        "commands": [
            { "name": "request", "description": "ask for a title" },
            { "name": "announce", "description": "post here", "dm": false },
        ],
    });
    let call = request("PUT", "/bots/commands", &bot, Some(body));
    let response = w.router.clone().oneshot(call).await.unwrap();
    assert_eq!(response.status(), StatusCode::NO_CONTENT);
    let dm = w.store.open_dm(w.admin, bot_id).await.unwrap();
    assert_eq!(w.offered(dm.id).await, ["seerr"]);
    assert_eq!(w.offered(w.general).await, ["seerr", "seerr"]);
}

#[tokio::test]
async fn a_bot_that_does_not_answer_here_does_not_shadow_one_that_does() {
    let w = world().await;
    let (_, first) = w.bot("first").await;
    let (second_id, second) = w.bot("second").await;
    assert_eq!(
        w.put(&first, json!([w.other.to_string()])).await,
        StatusCode::NO_CONTENT
    );
    // Registration refuses a clash now, so the second is the row an older server left.
    w.put(&second, Value::Null).await;
    sqlx::query("INSERT INTO bot_commands (bot_user_id, name, description, position) VALUES (?, 'request', 'ask', 0)")
        .bind(second_id.0)
        .execute(&w.pool)
        .await
        .unwrap();
    assert_eq!(w.offered(w.general).await, ["second"]);
    assert_eq!(w.offered(w.other).await, ["first"]);
}

#[tokio::test]
async fn unknown_channels_are_ignored_and_bad_ids_and_long_lists_refused() {
    let w = world().await;
    let (_, bot) = w.bot("seerr").await;
    let gone = json!([Uuid::now_v7(), w.other.to_string()]);
    assert_eq!(w.put(&bot, gone).await, StatusCode::NO_CONTENT);
    assert_eq!(w.offered(w.other).await, ["seerr"]);
    assert_eq!(w.put(&bot, json!(["nope"])).await, StatusCode::BAD_REQUEST);
    let many: Vec<Uuid> = (0..101).map(|_| Uuid::now_v7()).collect();
    assert_eq!(w.put(&bot, json!(many)).await, StatusCode::BAD_REQUEST);
}
