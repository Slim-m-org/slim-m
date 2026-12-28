// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pushes around letting people in: whoever may decide hears that somebody waits, bundled,
//! and whoever was let in hears that.

use axum::Router;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use crypto_box::SecretKey;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::join_notice::tell_waiting;
use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;
use slimm_server::presence::Visibility;
use slimm_server::push::PushSender;
use slimm_server::store::{NOTICE_EVERY_MS, Store};

use super::call_signals::register_device;
use super::harness::{
    MockRelay, SHORT_DEBOUNCE_MS, WAIT_TIMEOUT, app, push_config, register_user, spawn_mock_relay,
    wait_until,
};
use crate::support::app::call;
use crate::support::new_store_with_pool;
use crate::support::overwrite_harness::general_channel_id;
use crate::support::totp_clock::now_ms;

const A_MINUTE: i64 = 60 * 1000;

struct Space {
    app: Router,
    store: Store,
    push: PushSender,
    mock: MockRelay,
    owner: String,
    owner_id: UserId,
    owner_key: SecretKey,
    _guard: crate::support::TestDbGuard,
}

struct Person {
    id: UserId,
    token: String,
}

/// An open Space called Tea house where everybody new waits, and whose owner has a phone.
async fn space() -> Space {
    let (store, _pool, guard) = new_store_with_pool("join-notices").await;
    let (mock, relay_url) = spawn_mock_relay().await;
    let push = PushSender::with_debounce_window_ms(&push_config(&relay_url), SHORT_DEBOUNCE_MS)
        .expect("relay config is valid");
    let app = app(store.clone(), push.clone());
    let (owner, owner_id) = register_user(&store, "root").await;
    store.set_deployment_name("Tea house").await.unwrap();
    let owner_key = register_device(&app, &owner, "ios", "root", None).await;
    let space = Space {
        app,
        store,
        push,
        mock,
        owner,
        owner_id: owner_id.parse::<uuid::Uuid>().map(UserId).unwrap(),
        owner_key,
        _guard: guard,
    };
    space
        .done("PATCH", "/space/settings", json!({"join_policy": "open"}))
        .await;
    space.approval(true).await;
    space
}

impl Space {
    async fn done(&self, method: &str, route: &str, body: Value) {
        let (status, why) = call(&self.app, method, route, Some(&self.owner), Some(body)).await;
        assert!(status.is_success(), "{route}: {why}");
    }

    async fn approval(&self, on: bool) {
        self.done("PATCH", "/space/join-checks", json!({"approval": on}))
            .await;
    }

    async fn joins(&self, name: &str) -> Person {
        let body = json!({"username": name, "password": "hunter2hunter2", "device_name": "cli"});
        let (status, body) = call(&self.app, "POST", "/auth/register", None, Some(body)).await;
        assert!(status.is_success(), "{body}");
        Person {
            id: UserId(body["user_id"].as_str().unwrap().parse().unwrap()),
            token: body["access_token"].as_str().unwrap().to_owned(),
        }
    }

    async fn accept(&self, person: &Person) {
        let route = format!("/join/requests/{}/accept", person.id);
        self.done("POST", &route, json!({})).await;
    }

    /// Somebody who is in, with a phone, and `rights` of their own.
    async fn helper(&self, name: &str, rights: Permissions) -> UserId {
        let (token, id) = register_user(&self.store, name).await;
        register_device(&self.app, &token, "ios", name, None).await;
        let id = UserId(id.parse().unwrap());
        let role = self.store.create_role(name, rights, false).await.unwrap();
        self.store.assign_role(id, role).await.unwrap();
        id
    }

    async fn owner_writes(&self) {
        let general = general_channel_id(&self.store).await;
        let route = format!("/channels/{general}/messages");
        let message = json!({"id": uuid::Uuid::now_v7().to_string(), "content": "Tea?"});
        self.done("POST", &route, message).await;
    }

    async fn tell(&self, now: i64) {
        tell_waiting(&self.store, &self.push, now).await.unwrap();
    }

    /// The phones that were pushed to, once there are `count`; a moment later there are no more.
    async fn told(&self, count: usize) -> Vec<String> {
        wait_until(|| self.mock.all_messages().len() >= count, WAIT_TIMEOUT).await;
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        let messages = self.mock.all_messages();
        let mut phones: Vec<String> = messages
            .iter()
            .map(|message| message["token"].as_str().unwrap().to_owned())
            .collect();
        phones.sort();
        assert_eq!(phones.len(), count, "{phones:?}");
        phones
    }

    fn last_words(&self, key: &SecretKey) -> (String, String) {
        let last = self.mock.all_messages().pop().unwrap();
        let sealed = BASE64.decode(last["payload"].as_str().unwrap()).unwrap();
        let words: Value = serde_json::from_slice(&key.unseal(&sealed).unwrap()).unwrap();
        let word = |key: &str| words[key].as_str().unwrap().to_owned();
        (word("title"), word("body"))
    }
}

#[tokio::test]
async fn people_who_wait_make_one_notice_for_ten_minutes() {
    let space = space().await;
    let start = now_ms();
    space.joins("ada").await;
    space.tell(start).await;
    space.told(0).await;

    space.tell(start + A_MINUTE).await;
    space.told(1).await;
    let words = space.last_words(&space.owner_key);
    let somebody = "Somebody waits to be let in.";
    assert_eq!(words, ("Tea house".to_owned(), somebody.to_owned()));

    // They are told of ada once, however long ada waits.
    space.tell(start + 60 * A_MINUTE).await;
    space.told(1).await;
}

#[tokio::test]
async fn whoever_comes_in_between_is_in_the_next_notice() {
    let space = space().await;
    space.joins("ada").await;
    // As if the notice about ada had gone out only just now.
    let first = now_ms() + 31 * 1000;
    space.tell(first).await;
    space.told(1).await;
    tokio::time::sleep(std::time::Duration::from_millis(1100)).await;
    space.joins("bo").await;
    space.joins("cy").await;

    space.tell(first + NOTICE_EVERY_MS - 1).await;
    space.told(1).await;
    space.tell(first + NOTICE_EVERY_MS).await;
    space.told(2).await;
    let (_, body) = space.last_words(&space.owner_key);
    assert_eq!(body, "3 people wait to be let in.");
}

#[tokio::test]
async fn only_those_who_may_decide_and_want_to_hear_it_are_told() {
    let space = space().await;
    let let_in = Permissions::KICK_MEMBERS;
    space.helper("host", let_in).await;
    space.helper("roles", Permissions::MANAGE_ROLES).await;
    let muted = space.helper("muted", let_in).await;
    let nothing = space.helper("nothing", let_in).await;
    let busy = space.helper("busy", let_in).await;
    let asleep = space.helper("asleep", let_in).await;
    let store = &space.store;
    store.set_admin_alerts_muted(muted, true).await.unwrap();
    let preference = NotificationPreference::Nothing;
    store
        .set_notification_preference(nothing, preference)
        .await
        .unwrap();
    store
        .set_presence_visibility(busy, Visibility::Dnd)
        .await
        .unwrap();
    let until = Some(now_ms() + 60 * A_MINUTE);
    store.set_notification_snooze(asleep, until).await.unwrap();

    space.joins("ada").await;
    space.tell(now_ms() + A_MINUTE).await;
    assert_eq!(space.told(2).await, ["host", "root"]);
}

#[tokio::test]
async fn whoever_is_let_in_hears_it_and_nothing_else_before() {
    let space = space().await;
    let ada = space.joins("ada").await;
    let key = register_device(&space.app, &ada.token, "ios", "ada", None).await;
    let looks_away = json!({"state": "paused"});
    let route = "/push/lifecycle";
    let (status, why) = call(&space.app, "PUT", route, Some(&ada.token), Some(looks_away)).await;
    assert!(status.is_success(), "{why}");
    let reachable = space.store.users_with_push_devices().await.unwrap();
    assert_eq!(reachable, [space.owner_id], "no message wakes who waits");

    space.owner_writes().await;
    space.told(0).await;

    space.accept(&ada).await;
    assert_eq!(space.told(1).await, ["ada"]);
    let words = space.last_words(&key);
    let expected = ("You're in", "You can open Tea house now.");
    assert_eq!((words.0.as_str(), words.1.as_str()), expected);
    let reachable = space.store.users_with_push_devices().await.unwrap();
    assert!(reachable.contains(&ada.id));
    // Held back from posting links and files, but not from hearing the others.
    let left = space.store.new_account_seconds_left(ada.id).await.unwrap();
    assert!(left.is_some());
    space.owner_writes().await;
    assert_eq!(space.told(2).await, ["ada", "ada"]);

    // Accepting twice, which two moderators do, says it once.
    space.accept(&ada).await;
    space.told(2).await;
}

#[tokio::test]
async fn a_setting_that_lets_people_in_tells_them_too() {
    let space = space().await;
    let ada = space.joins("ada").await;
    register_device(&space.app, &ada.token, "ios", "ada", None).await;
    space.approval(false).await;
    assert_eq!(space.told(1).await, ["ada"]);
    // Nobody waits any more, so there is nothing to tell the others.
    space.tell(now_ms() + A_MINUTE).await;
    space.told(1).await;
}
