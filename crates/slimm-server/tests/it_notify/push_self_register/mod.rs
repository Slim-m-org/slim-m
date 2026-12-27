// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server with a relay address and no key gets one by itself, once, and replaces one the relay
//! refuses (decision 0168).

mod stand_in;

use std::time::Duration;

use serde_json::json;
use slimm_server::admin_alerts::{Monitor, MonitorSettings};
use slimm_server::data_key::DataKey;
use slimm_server::push::RelayStanding;
use slimm_server::state::AppState;
use tokio::net::TcpListener;

use self::stand_in::{PAUSE, StandIn, World};
use crate::push_endpoints::harness::{register_push, register_user};
use crate::support::app as http;
use crate::support::wait::{wait_until, wait_until_async};

/// Long enough for several more tries, had there been any.
const QUIET: Duration = PAUSE.saturating_mul(8);

async fn gets_push(server: &AppState) {
    wait_until("push is on", || server.push.is_enabled()).await;
}

async fn stands(server: &AppState, standing: RelayStanding) {
    let what = format!("{standing:?}");
    wait_until(&what, || server.push.relay_standing() == standing).await;
}

async fn version(server: &AppState) -> (bool, bool) {
    let app = slimm_server::http::router(server.clone());
    let (_, version) = http::call(&app, "GET", "/version", None, None).await;
    let says = |name: &str| version[name].as_bool().unwrap();
    (says("push_enabled"), says("push_pending"))
}

/// The open push relay alerts after one look of the monitor.
async fn alerts(server: &AppState, managed: bool) -> Vec<String> {
    let settings = MonitorSettings {
        data_dir: std::env::temp_dir(),
        backup_status_dir: None,
        min_disk_free_mb: 0,
        managed,
    };
    let mut monitor = Monitor::new(server, settings);
    monitor.tick(0, Duration::from_secs(60)).await;
    let open = server.store.open_admin_alert_subjects("push_relay").await;
    open.unwrap()
}

/// Two members, the second with a phone, and a channel to write in.
struct People {
    writer: String,
    channel: slimm_server::ids::ChannelId,
}

async fn people(server: &AppState) -> People {
    use slimm_server::permissions::Permissions;
    let everybody = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let store = &server.store;
    store
        .create_role("everyone", everybody, true)
        .await
        .unwrap();
    let channel = store.create_channel("general", "text").await.unwrap().id;
    let (writer, _) = register_user(store, "alice").await;
    let (reader, _) = register_user(store, "bob").await;
    let app = slimm_server::http::router(server.clone());
    register_push(&app, &reader, "bobs-token").await;
    People { writer, channel }
}

async fn write(server: &AppState, people: &People) {
    let app = slimm_server::http::router(server.clone());
    let path = format!("/channels/{}/messages", people.channel);
    let id = slimm_server::ids::MessageId::generate().to_string();
    let body = json!({"id": id, "content": "Tea?"});
    let (status, answer) = http::call_as(&app, "POST", &path, &people.writer, Some(body)).await;
    assert!(status.is_success(), "{answer}");
}

#[tokio::test]
async fn the_first_start_gets_a_key_and_later_ones_keep_it() {
    let (relay, url) = StandIn::start().await;
    let world = World::new().await;
    let server = world.start(&url, "").await;
    gets_push(&server).await;
    assert_eq!(version(&server).await, (true, false));
    assert_eq!(relay.asked(), [json!({})], "nothing names this Space");

    wait_until_stored(&world).await;
    let rows = world.rows().await;
    let sealed = rows[0].1.as_deref().unwrap();
    assert!(sealed.starts_with("enc1:") && !sealed.contains(&relay.issued()[0]));

    let people = people(&server).await;
    // One relay, whether or not its address ends in a slash.
    for address in [url.clone(), format!("{url}/")] {
        let next = world.start(&address, "").await;
        assert_eq!(version(&next).await, (true, false), "on from the start");
        write(&next, &people).await;
    }
    wait_until("both went out", || relay.sent_with().len() == 2).await;
    assert_eq!(relay.issued().len(), 1);
    assert_eq!(relay.sent_with(), [relay.issued(), relay.issued()].concat());
}

async fn wait_until_stored(world: &World) {
    wait_until_async("the key is stored", || async {
        world.rows().await.iter().any(|(_, key)| key.is_some())
    })
    .await;
}

#[tokio::test]
async fn a_relay_that_is_down_is_asked_again_until_it_is_up() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    drop(listener);
    let world = World::new().await;
    let server = world.start(&format!("http://{address}"), "").await;
    assert!(!version(&server).await.0);
    stands(&server, RelayStanding::NoAnswer { tries: 3 }).await;
    assert_eq!(version(&server).await, (false, false));
    assert_eq!(alerts(&server, false).await, ["key"]);
    assert!(
        alerts(&server, true).await.is_empty(),
        "nobody there can act on it"
    );

    let relay = StandIn::default();
    let listener = TcpListener::bind(address).await.unwrap();
    relay.clone().serve(listener);
    gets_push(&server).await;
    assert_eq!(relay.issued().len(), 1);
    assert!(alerts(&server, false).await.is_empty());
}

#[tokio::test]
async fn a_slow_relay_is_waited_for_without_saying_push_is_missing() {
    // Takes connections by its backlog and never answers.
    let slow = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", slow.local_addr().unwrap());
    let world = World::new().await;
    let server = world.start(&url, "").await;
    assert_eq!(version(&server).await, (false, true));
    tokio::time::sleep(QUIET).await;
    assert_eq!(version(&server).await, (false, true));
    assert!(alerts(&server, false).await.is_empty());
}

#[tokio::test]
async fn a_start_in_the_pause_asks_nothing() {
    let (relay, url) = StandIn::start().await;
    relay.refuse_next(429, Some("600"));
    let world = World::new().await;
    let first = world.start(&url, "").await;
    stands(&first, RelayStanding::NoAnswer { tries: 1 }).await;
    for _ in 0..3 {
        let next = world.start(&url, "").await;
        stands(&next, RelayStanding::NoAnswer { tries: 1 }).await;
    }
    tokio::time::sleep(QUIET).await;
    assert_eq!(relay.asked().len(), 1);

    world.a_day_passes().await;
    let next = world.start(&url, "").await;
    gets_push(&next).await;
    assert_eq!(relay.asked().len(), 2);
}

#[tokio::test]
async fn retry_after_is_kept_to() {
    let (relay, url) = StandIn::start().await;
    relay.refuse_next(429, Some("1"));
    let world = World::new().await;
    let started = std::time::Instant::now();
    let server = world.start(&url, "").await;
    gets_push(&server).await;
    assert!(started.elapsed() >= Duration::from_secs(1));
    assert_eq!(relay.asked().len(), 2);
}

#[tokio::test]
async fn a_full_relay_and_a_wrong_address_are_told_apart() {
    let refusals = [
        (403, RelayStanding::Full),
        (404, RelayStanding::NotARelay { status: 404 }),
    ];
    for (status, standing) in refusals {
        let (relay, url) = StandIn::start().await;
        relay.refuse_next(status, None);
        let world = World::new().await;
        let server = world.start(&url, "").await;
        stands(&server, standing).await;
        assert_eq!(alerts(&server, false).await, ["key"]);
        tokio::time::sleep(QUIET).await;
        assert_eq!(relay.asked().len(), 1, "a no is not asked again soon");
    }
}

#[tokio::test]
async fn a_refused_key_is_replaced_once_a_day_at_most() {
    let (relay, url) = StandIn::start().await;
    let world = World::new().await;
    let server = world.start(&url, "").await;
    gets_push(&server).await;
    wait_until_stored(&world).await;
    let people = people(&server).await;

    // The key is a moment old, so it is not replaced yet.
    relay.forget_all_keys();
    write(&server, &people).await;
    stands(&server, RelayStanding::KeyRefused { is_own: true }).await;
    assert_eq!(version(&server).await, (false, false));
    assert_eq!(alerts(&server, false).await, ["key"]);
    tokio::time::sleep(QUIET).await;
    assert_eq!(relay.issued().len(), 1);

    world.a_day_passes().await;
    let next = world.start(&url, "").await;
    write(&next, &people).await;
    wait_until("a second key", || relay.issued().len() == 2).await;
    gets_push(&next).await;
    write(&next, &people).await;
    wait_until("the new key is used", || !relay.sent_with().is_empty()).await;
    assert_eq!(relay.sent_with()[0], relay.issued()[1]);
    assert!(alerts(&next, false).await.is_empty());
}

/// A clock that is set back a little makes the stored wait longer than any that is planned.
#[tokio::test]
async fn a_clock_set_back_does_not_shorten_the_day() {
    let (relay, url) = StandIn::start().await;
    let world = World::new().await;
    let server = world.start(&url, "").await;
    gets_push(&server).await;
    wait_until_stored(&world).await;
    sqlx::query("UPDATE push_relay_keys SET next_try_at = next_try_at + 60000")
        .execute(&world.pool)
        .await
        .unwrap();
    relay.forget_all_keys();
    write(&server, &people(&server).await).await;
    stands(&server, RelayStanding::KeyRefused { is_own: true }).await;
    tokio::time::sleep(QUIET).await;
    assert_eq!(relay.asked().len(), 1);
}

#[tokio::test]
async fn a_key_the_data_key_does_not_open_is_replaced_at_once_and_only_once_a_day() {
    let (relay, url) = StandIn::start().await;
    let mut world = World::new().await;
    gets_push(&world.start(&url, "").await).await;
    wait_until_stored(&world).await;
    let before = world.rows().await;

    world.store = world.store.clone().with_data_key(DataKey::ephemeral());
    let server = world.start(&url, "").await;
    gets_push(&server).await;
    let is_replaced = || async { world.rows().await != before };
    wait_until_async("the new key is stored", is_replaced).await;
    assert_eq!(relay.issued().len(), 2);

    // As on a machine that makes a new data key at every start.
    for _ in 0..3 {
        world.store = world.store.clone().with_data_key(DataKey::ephemeral());
        let server = world.start(&url, "").await;
        stands(&server, RelayStanding::NoAnswer { tries: 1 }).await;
    }
    tokio::time::sleep(QUIET).await;
    assert_eq!(relay.asked().len(), 2);
}

#[tokio::test]
async fn another_relay_gives_its_own_key_and_the_first_one_is_kept() {
    let (first, first_url) = StandIn::start().await;
    let (second, second_url) = StandIn::start().await;
    let world = World::new().await;
    for (relay, url) in [
        (&first, &first_url),
        (&second, &second_url),
        (&first, &first_url),
    ] {
        let server = world.start(url, "").await;
        gets_push(&server).await;
        wait_until_async("the key is stored", || async {
            let rows = world.rows().await;
            rows.iter().any(|(of, key)| of == url && key.is_some())
        })
        .await;
        assert_eq!(relay.issued().len(), 1);
    }
}

#[tokio::test]
async fn a_key_from_the_settings_wins_and_is_never_replaced() {
    let (relay, url) = StandIn::start().await;
    let world = World::new().await;
    gets_push(&world.start(&url, "").await).await;
    wait_until_stored(&world).await;
    world.a_day_passes().await;

    let server = world.start(&url, "smr_the_operators").await;
    assert_eq!(version(&server).await, (true, false));
    write(&server, &people(&server).await).await;
    stands(&server, RelayStanding::KeyRefused { is_own: false }).await;
    assert_eq!(alerts(&server, false).await, ["key"]);
    tokio::time::sleep(QUIET).await;
    assert_eq!(relay.asked().len(), 1);
}

#[tokio::test]
async fn a_blank_address_stays_silent() {
    let (relay, url) = StandIn::start().await;
    let world = World::new().await;
    gets_push(&world.start(&url, "").await).await;
    wait_until_stored(&world).await;

    // Blank as a compose file hands it on, alone and beside a key nobody took out.
    for key in ["", "smr_left_over"] {
        let server = world.start("", key).await;
        write_once(&server).await;
        assert_eq!(server.push.relay_standing(), RelayStanding::Off);
        assert_eq!(version(&server).await, (false, false));
        assert!(alerts(&server, false).await.is_empty());
    }
    tokio::time::sleep(QUIET).await;
    assert_eq!((relay.asked().len(), relay.sent_with().len()), (1, 0));
}

async fn write_once(server: &AppState) {
    if server.store.is_bootstrapped().await.unwrap() {
        return;
    }
    let people = people(server).await;
    write(server, &people).await;
}

/// Before it could get a key, a server with an unsafe address and no key started without push.
#[tokio::test]
async fn an_unsafe_address_without_a_key_turns_push_off_and_not_the_server() {
    let world = World::new().await;
    let server = world.start("http://relay.example", "").await;
    assert_eq!(server.push.relay_standing(), RelayStanding::Off);
    assert!(world.rows().await.is_empty());
}
