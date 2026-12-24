// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever stores a message that is pushed also stores what a later push of it needs to know.
//! One case for each caller of `PushSender::owed`; a missed call is in `it_notify`.

use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::push::PushSender;
use sqlx::{Connection, SqliteConnection};

use crate::support;
use support::module_hooks_world::install_surface_app;
use support::module_world::{Install, World, post_request, world_with};
use support::wasm_fixtures::host_call_loop_wasm;

/// Nobody has a device here, so each row is gone in a moment; the trigger keeps a copy.
const KEEP_A_COPY: &str = "CREATE TABLE copies AS SELECT * FROM push_outbox;
    CREATE TRIGGER copies AFTER INSERT ON push_outbox BEGIN
        INSERT INTO copies SELECT * FROM push_outbox WHERE message_id = NEW.message_id;
    END;";

struct Rows {
    world: World,
    channel: ChannelId,
    db: SqliteConnection,
}

type Row = (bool, Option<UserId>, Option<Vec<u8>>, Option<Vec<u8>>);

async fn rows(name: &str) -> Rows {
    let config = Config {
        push_relay_url: Some("http://127.0.0.1:9".to_owned()),
        push_relay_key: Some("nobody-listens".to_owned()),
        ..Config::default()
    };
    let push = PushSender::new(&config).unwrap();
    let world = world_with(name, |state| state.push(push)).await;
    let channel = world.store.create_channel("general", "text").await;
    let channel = channel.unwrap().id;
    let url = format!("sqlite://{}", world.db_path);
    let mut db = SqliteConnection::connect(&url).await.unwrap();
    sqlx::raw_sql(KEEP_A_COPY).execute(&mut db).await.unwrap();
    Rows { world, channel, db }
}

impl Rows {
    async fn post(&self, path: &str, body: Value) -> Value {
        let (status, answer) = self.world.call_json("POST", path, body).await;
        assert_eq!(status, 200, "{answer}");
        answer
    }

    /// Whether a reply pings, whose word a mass mention is, who may be mentioned, who was here.
    async fn last(&mut self) -> Row {
        let row = sqlx::query_as(
            "SELECT mention_reply, mass_authority_user_id, mention_only, here
             FROM copies ORDER BY rowid DESC LIMIT 1",
        );
        row.fetch_one(&mut self.db).await.expect("a row")
    }
}

fn message(content: &str) -> Value {
    json!({ "id": MessageId::generate().to_string(), "content": content })
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_keeps_its_reply_ping_and_who_was_here() {
    let mut rows = rows("slimm-push-rows-message").await;
    let nia = rows.world.user.id;
    let bob = rows.world.store.create_user("bob", "Bob").await.unwrap().id;
    let path = format!("/channels/{}/messages", rows.channel);
    let first = rows.post(&path, message("Tea?")).await;
    assert_eq!(rows.last().await, (false, Some(nia), None, None));

    rows.world.hub.presence().connect(bob);
    let store = &rows.world.store;
    let shut_out = store.create_user("cleo", "Cleo").await.unwrap().id;
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    let hidden = store.set_member_overwrite(rows.channel, shut_out, none, view);
    hidden.await.unwrap();
    rows.world.hub.presence().connect(shut_out);
    let mut reply = message("@here Tea!");
    reply["reply_to_id"] = first["id"].clone();
    reply["mention_reply"] = json!(true);
    rows.post(&path, reply).await;
    let here = Some(bob.0.into_bytes().to_vec());
    assert_eq!(rows.last().await, (true, Some(nia), None, here));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_poll_keeps_its_author_as_authority() {
    let mut rows = rows("slimm-push-rows-poll").await;
    let mut poll = message("@here choose");
    poll["question"] = json!("Tea?");
    poll["options"] = json!(["yes", "no"]);
    let path = format!("/channels/{}/messages/polls", rows.channel);
    rows.post(&path, poll).await;
    let here = Some(Vec::new());
    let nia = rows.world.user.id;
    assert_eq!(rows.last().await, (false, Some(nia), None, here));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_webhook_keeps_whom_it_may_mention() {
    let mut rows = rows("slimm-push-rows-webhook").await;
    let nia = rows.world.user.id;
    let store = &rows.world.store;
    let made = store.create_webhook(rows.channel, "alerts", nia).await;
    let made = made.unwrap();
    let path = format!("/webhooks/{}/{}?wait=true", made.webhook.id, made.token);
    let only_nia = json!({ "parse": [], "users": [nia.to_string()] });
    for (allowed, only) in [
        (Value::Null, None),
        (only_nia, Some(nia.0.into_bytes().to_vec())),
    ] {
        let mut body = json!({ "content": "done" });
        if !allowed.is_null() {
            body["allowed_mentions"] = allowed;
        }
        rows.post(&path, body).await;
        let (_, authority, mention_only, _) = rows.last().await;
        assert!(authority.is_some_and(|id| id != nia));
        assert_eq!(mention_only, only);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_app_launch_keeps_its_author_as_authority() {
    let mut rows = rows("slimm-push-rows-app").await;
    install_surface_app(&rows.world).await;
    let mut launch = message("come play");
    launch["module_id"] = json!("widget");
    launch["command"] = json!("surf");
    let path = format!("/channels/{}/messages/apps", rows.channel);
    rows.post(&path, launch).await;
    let nia = rows.world.user.id;
    assert_eq!(rows.last().await, (false, Some(nia), None, None));
}

/// This one has no account of its own, so its mass mentions reach nobody.
#[tokio::test(flavor = "multi_thread")]
async fn a_modules_post_keeps_a_row_too() {
    let mut rows = rows("slimm-push-rows-module").await;
    let post = post_request(&rows.channel.to_string(), "done");
    let install = Install {
        id: "poster",
        wasm: host_call_loop_wasm(&post, 1),
        declared: &["message.post"],
        approved_host: &["message.post"],
    };
    rows.world.install(install).await;
    rows.world.run_in("poster", Some(rows.channel)).await;
    assert_eq!(rows.last().await, (false, None, None, None));
}
