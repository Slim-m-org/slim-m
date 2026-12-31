// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A push outlives the process that was to send it, and a relay that is down for a while.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::push::{PushSender, outbox};
use slimm_server::state::AppState;
use slimm_server::store::{NewMessage, PUSH_LIFE_MS, SendRules, Store, Wake};
use sqlx::SqlitePool;

use crate::push_endpoints::harness::{
    MockRelay, SHORT_DEBOUNCE_MS, WAIT_TIMEOUT, push_config, register_push, register_user,
    spawn_mock_relay, wait_until, wait_until_async,
};
use crate::support::{TestDbGuard, app as http};

pub(super) fn now_ms() -> i64 {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    now.unwrap().as_millis() as i64
}

pub(super) struct World {
    pub(super) state: AppState,
    pub(super) pool: SqlitePool,
    pub(super) relay: MockRelay,
    relay_url: String,
    pub(super) channel: ChannelId,
    pub(super) alice: (String, UserId),
    pub(super) bob: (String, UserId),
    pub(super) bobs_key: crypto_box::SecretKey,
    _guard: TestDbGuard,
}

fn person((token, id): (String, String)) -> (String, UserId) {
    (token, UserId(id.parse().unwrap()))
}

pub(super) async fn world() -> World {
    world_with_bursts_of(SHORT_DEBOUNCE_MS).await
}

pub(super) async fn world_with_bursts_of(window_ms: i64) -> World {
    let (relay, url) = spawn_mock_relay().await;
    let push = PushSender::with_debounce_window_ms(&push_config(&url), window_ms).unwrap();
    world_with((relay, url), push).await
}

async fn world_with((relay, relay_url): (MockRelay, String), push: PushSender) -> World {
    let (store, pool, guard) = crate::support::new_store_with_pool("slimm-push-outbox-test").await;
    let everybody = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let role = store.create_role("everyone", everybody, true).await;
    role.unwrap();
    let channel = store.create_channel("general", "text").await.unwrap().id;
    let state = http::builder(store.clone()).push(push).build();
    let alice = person(register_user(&store, "alice").await);
    let bob = person(register_user(&store, "bob").await);
    let app = slimm_server::http::router(state.clone());
    let bobs_key = register_push(&app, &bob.0, "bobs-token").await;
    World {
        state,
        pool,
        relay,
        relay_url,
        channel,
        alice,
        bob,
        bobs_key,
        _guard: guard,
    }
}

impl World {
    pub(super) fn store(&self) -> &Store {
        &self.state.store
    }

    /// Over HTTP, the whole way.
    pub(super) async fn send(&self, content: &str) -> MessageId {
        let id = MessageId::generate();
        let app = slimm_server::http::router(self.state.clone());
        let path = format!("/channels/{}/messages", self.channel);
        let body = json!({"id": id.to_string(), "content": content});
        let (status, answer) = http::call_as(&app, "POST", &path, &self.alice.0, Some(body)).await;
        assert!(status.is_success(), "{answer}");
        id
    }

    /// Stored by a server that was killed before it pushed anything.
    pub(super) async fn left(&self, content: &str, wake: Wake) -> MessageId {
        let id = MessageId::generate();
        let message = NewMessage::plain(self.channel, self.alice.1, id, content);
        let presence = self.state.hub.presence();
        let said = (self.channel, content);
        let owed = self.state.push.owed(wake, said, (self.store(), &presence));
        let rules = SendRules {
            slow_mode_window_ms: None,
            read_by_author: false,
            hides_previews: false,
            to_discord: None,
            wake: owed.await,
        };
        let sent = self.store().send_message_with(message, rules);
        sent.await.unwrap();
        id
    }

    /// What a server does that starts now.
    pub(super) async fn wake_up(&self) {
        outbox::pass(&self.state, now_ms() + 1).await.unwrap();
    }

    /// A server of its own on the same database, which knows nothing of the first one's pushes.
    pub(super) fn next_server(&self) -> AppState {
        let push = push_config(&self.relay_url);
        let mut next = self.state.clone();
        next.push = PushSender::with_debounce_window_ms(&push, SHORT_DEBOUNCE_MS).unwrap();
        next
    }

    pub(super) async fn waiting(&self) -> i64 {
        let rows = sqlx::query_scalar("SELECT COUNT(*) FROM push_outbox");
        rows.fetch_one(&self.pool).await.unwrap()
    }

    pub(super) async fn settles(&self) {
        let is_empty = || async { self.waiting().await == 0 };
        assert!(wait_until_async(is_empty, WAIT_TIMEOUT).await);
    }

    /// Until `count` messages wait for another try.
    pub(super) async fn has_postponed(&self, count: i64) {
        let is_planned = || async {
            let sql = "SELECT COUNT(*) FROM push_outbox WHERE waiting IS NOT NULL";
            let rows = sqlx::query_scalar::<_, i64>(sql);
            rows.fetch_one(&self.pool).await.unwrap() == count
        };
        assert!(wait_until_async(is_planned, WAIT_TIMEOUT).await);
    }

    pub(super) async fn make_due(&self) {
        let sql = "UPDATE push_outbox SET next_try_at = 0";
        sqlx::query(sql).execute(&self.pool).await.unwrap();
    }

    pub(super) fn tokens(&self) -> Vec<String> {
        let messages = self.relay.all_messages().into_iter();
        messages
            .map(|m| m["token"].as_str().unwrap().to_owned())
            .collect()
    }

    /// Every device asks for the words themselves.
    pub(super) async fn wants_text(&self) {
        for wants_text in ["users", "devices"] {
            let sql = format!("UPDATE {wants_text} SET push_include_content = 1");
            sqlx::query(sqlx::AssertSqlSafe(sql))
                .execute(&self.pool)
                .await
                .unwrap();
        }
    }

    /// What Bob's phone reads in a push.
    pub(super) fn opened(&self, pushed: &Value) -> Value {
        let sealed = BASE64.decode(pushed["payload"].as_str().unwrap()).unwrap();
        serde_json::from_slice(&self.bobs_key.unseal(&sealed).unwrap()).unwrap()
    }

    pub(super) async fn sql(&self, sql: &'static str) {
        sqlx::query(sql).execute(&self.pool).await.unwrap();
    }
}

#[tokio::test]
async fn a_push_the_relay_took_leaves_nothing_behind() {
    let world = world().await;
    let id = world.send("Tea?").await;
    assert!(wait_until(|| world.relay.call_count() == 1, WAIT_TIMEOUT).await);
    world.settles().await;
    world.wake_up().await;
    assert_eq!(world.relay.call_count(), 1);
    let ids = world.relay.send_ids().remove(0).expect("a send id");
    assert!(!ids.contains(&id.to_string()) && ids.len() == 24, "{ids}");
}

#[tokio::test]
async fn a_message_a_killed_server_stored_is_pushed_once_by_the_next() {
    let world = world().await;
    world.left("Tea?", Wake::by(world.alice.1)).await;
    let is_mine = now_ms() - 60_000;
    outbox::pass(&world.state, is_mine).await.unwrap();
    assert_eq!(world.relay.call_count(), 0, "its own server is at it");

    world.wake_up().await;
    world.settles().await;
    world.wake_up().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

/// Killed after the relay took it and before the row was gone, so the relay sees it twice.
#[tokio::test]
async fn a_repeat_names_itself_as_one() {
    let world = world().await;
    world.left("Tea?", Wake::by(world.alice.1)).await;
    let rows = "CREATE TABLE before AS SELECT * FROM push_outbox";
    sqlx::query(rows).execute(&world.pool).await.unwrap();
    world.wake_up().await;
    world.settles().await;
    let again = "INSERT INTO push_outbox SELECT * FROM before";
    sqlx::query(again).execute(&world.pool).await.unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(
        2 * SHORT_DEBOUNCE_MS as u64,
    ))
    .await;
    world.wake_up().await;
    world.settles().await;
    let ids = world.relay.send_ids();
    assert_eq!(ids.len(), 2);
    assert!(ids[0].is_some() && ids[0] == ids[1], "{ids:?}");
}

#[tokio::test]
async fn an_unreachable_relay_gets_it_later() {
    let world = world().await;
    world.relay.fail_next_calls(3);
    let before = now_ms();
    world.send("Tea?").await;
    world.has_postponed(1).await;
    let next = world.store().next_push_try().await.unwrap().unwrap();
    assert!(
        (30_000..45_000).contains(&(next - before)),
        "{}",
        next - before
    );
    outbox::pass(&world.state, before).await.unwrap();
    assert_eq!(world.relay.attempt_count(), 3, "not before its time");

    world.make_due().await;
    outbox::pass(&world.state, before).await.unwrap();
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

#[tokio::test]
async fn only_the_device_the_relay_did_not_take_is_tried_again() {
    let world = world().await;
    let (carol, _) = register_user(world.store(), "carol").await;
    let tablet = world.store().open_session(world.bob.1, "tablet").await;
    let tablet = tablet.unwrap().access_token;
    let app = slimm_server::http::router(world.state.clone());
    register_push(&app, &carol, "carols-token").await;
    register_push(&app, &tablet, "tablets-token").await;
    for _ in 0..3 {
        world.relay.answer_once("bobs-token", "retry");
    }
    world.left("Tea?", Wake::by(world.alice.1)).await;
    world.wake_up().await;
    world.has_postponed(1).await;
    let before = world.tokens().len();
    // Past the burst window that the tablet's push has opened for Bob.
    tokio::time::sleep(std::time::Duration::from_millis(
        2 * SHORT_DEBOUNCE_MS as u64,
    ))
    .await;
    world.make_due().await;
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.tokens()[before..], ["bobs-token"]);
}

#[tokio::test]
async fn it_says_what_the_message_says_by_then() {
    let world = world().await;
    world.wants_text().await;
    let id = world.left("Secret", Wake::by(world.alice.1)).await;
    let edited = world.store().edit_message(id, "Tea?", world.alice.1);
    edited.await.unwrap();
    world.wake_up().await;
    world.settles().await;
    let pushed = world.relay.all_messages().remove(0);
    assert_eq!(world.opened(&pushed)["body"], "Tea?");
}

#[tokio::test]
async fn nobody_is_woken_for_what_is_gone_read_or_too_old() {
    let world = world().await;
    let gone = world.left("Gone", Wake::by(world.alice.1)).await;
    let deleted = world.store().delete_message(gone, world.alice.1);
    deleted.await.unwrap();
    world.wake_up().await;
    world.settles().await;

    let old = world.left("Old", Wake::by(world.alice.1)).await;
    let sql = "UPDATE push_outbox SET made_at = made_at - ?";
    let aged = sqlx::query(sql).bind(PUSH_LIFE_MS);
    aged.execute(&world.pool).await.unwrap();
    world.wake_up().await;
    assert_eq!(world.waiting().await, 0);

    let read = world.left("Read", Wake::by(world.alice.1)).await;
    let last = world.store().message(read).await.unwrap().unwrap().seq;
    let marked = world.store().mark_read(world.bob.1, world.channel, last.0);
    marked.await.unwrap();
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.relay.attempt_count(), 0, "{gone} {old} {read}");
}

#[tokio::test]
async fn who_is_mentioned_survives_too() {
    let world = world().await;
    let bobs = MessageId::generate();
    let question = NewMessage::plain(world.channel, world.bob.1, bobs, "Tea?");
    world.store().send_message(question).await.unwrap();
    let mut reply = NewMessage::plain(world.channel, world.alice.1, MessageId::generate(), "Yes");
    reply.reply_to_id = Some(bobs);
    let wake = Wake {
        mention_reply: true,
        ..Wake::by(world.alice.1)
    };
    let rules = SendRules {
        slow_mode_window_ms: None,
        read_by_author: false,
        hides_previews: false,
        to_discord: None,
        wake: Some(wake),
    };
    let sent = world.store().send_message_with(reply, rules);
    sent.await.unwrap();
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.relay.all_messages()[0]["kind"], "mention");
}

#[tokio::test]
async fn a_webhook_that_names_nobody_still_names_nobody_later() {
    let world = world().await;
    let named = Wake::by(world.alice.1);
    let quiet = Wake {
        mention_only: Some(Vec::new()),
        ..named.clone()
    };
    for (wake, kind) in [(quiet, "message"), (named, "mention")] {
        world.left("@bob Tea?", wake).await;
        world.wake_up().await;
        world.settles().await;
        let last = world.relay.all_messages().pop().unwrap();
        assert_eq!(last["kind"], kind);
    }
}

/// The row would stay, since nothing would ever take it out.
#[tokio::test]
async fn without_a_relay_nothing_is_written() {
    let (relay, _) = spawn_mock_relay().await;
    let world = world_with((relay, String::new()), PushSender::disabled()).await;
    world.send("Tea?").await;
    assert_eq!(world.waiting().await, 0);
}
