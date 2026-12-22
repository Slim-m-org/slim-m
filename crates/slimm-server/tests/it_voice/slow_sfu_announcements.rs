// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A change that also ends or empties a call is announced at once, not once the media server answers.

use std::time::Duration;

use axum::Router;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use slimm_server::ids::ChannelId;
use slimm_server::store::Store;
use slimm_server::voice::VoiceService;
use tokio::net::TcpListener;
use tokio::sync::broadcast::Receiver;
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, register_token_id as register, request};

/// Well under the voice client's own timeout, which is how late the announcement used to be.
const AT_ONCE: Duration = Duration::from_secs(2);

struct World {
    store: Store,
    app: Router,
    hub: Hub,
    admin: String,
    /// Accepts connections in its backlog and never answers one.
    _silent_sfu: TcpListener,
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let silent_sfu = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", silent_sfu.local_addr().unwrap());
    let (store, guard) = support::new_store("slimm-slow-sfu-announcements").await;
    let hub = Hub::new();
    let app = support::app::builder(store.clone())
        .hub(hub.clone())
        .voice(VoiceService::for_test(
            &url,
            "key",
            "a-secret-at-least-32-chars-long!",
        ))
        .router();
    let (admin, _) = register(&store, "root").await;
    World {
        store,
        app,
        hub,
        admin,
        _silent_sfu: silent_sfu,
        _guard: guard,
    }
}

impl World {
    /// Sends the request and expects every one of `wanted` while the media server still keeps it waiting.
    async fn announces(
        &self,
        (method, uri, token): (&str, &str, &str),
        body: Option<Value>,
        wanted: &[fn(&Event) -> Option<ChannelId>],
        channel: ChannelId,
    ) {
        let mut events = self.hub.subscribe();
        let sent = tokio::spawn(
            self.app
                .clone()
                .oneshot(request(method, uri, Some(token), body)),
        );
        for matches in wanted {
            tokio::time::timeout(AT_ONCE, next(&mut events, *matches, channel))
                .await
                .unwrap_or_else(|_| panic!("{method} {uri} was not announced at once"));
        }
        assert!(
            !sent.is_finished(),
            "the media server never kept it waiting"
        );
        sent.abort();
    }

    async fn group(&self) -> (ChannelId, String) {
        let (alice, _) = register(&self.store, "alice").await;
        let (_, bob) = register(&self.store, "bob").await;
        let (_, carol) = register(&self.store, "carol").await;
        let made = self
            .app
            .clone()
            .oneshot(request(
                "POST",
                "/dms/groups",
                Some(&alice),
                Some(json!({ "user_ids": [bob, carol] })),
            ))
            .await
            .unwrap();
        let body = json_body(made).await;
        let id = body["channel_id"].as_str().unwrap().parse().unwrap();
        (ChannelId(id), alice)
    }
}

async fn next(
    events: &mut Receiver<Event>,
    matches: fn(&Event) -> Option<ChannelId>,
    channel: ChannelId,
) {
    loop {
        let event = events.recv().await.unwrap();
        let inner = match &event {
            Event::Stamped { event, .. } => event,
            other => other,
        };
        if matches(inner) == Some(channel) {
            return;
        }
    }
}

fn deleted(event: &Event) -> Option<ChannelId> {
    match event {
        Event::ChannelDeleted { channel_id } => Some(*channel_id),
        _ => None,
    }
}

fn updated(event: &Event) -> Option<ChannelId> {
    match event {
        Event::ChannelUpdated(channel, _) => Some(channel.id),
        _ => None,
    }
}

fn dm_changed(event: &Event) -> Option<ChannelId> {
    match event {
        Event::DmChanged { channel_id } => Some(*channel_id),
        _ => None,
    }
}

fn dm_left(event: &Event) -> Option<ChannelId> {
    match event {
        Event::DmLeft { channel_id, .. } => Some(*channel_id),
        _ => None,
    }
}

#[tokio::test]
async fn a_deleted_channel_is_announced_before_its_call_has_ended() {
    let w = world().await;
    let channel = w.store.create_channel("lounge", "voice").await.unwrap().id;
    let uri = format!("/channels/{channel}");
    w.announces(("DELETE", &uri, &w.admin), None, &[deleted], channel)
        .await;
}

#[tokio::test]
async fn a_call_turned_off_is_announced_before_it_has_ended() {
    let w = world().await;
    let channel = w.store.create_channel("board", "canvas").await.unwrap().id;
    let uri = format!("/channels/{channel}");
    let off = Some(json!({ "voice_enabled": false }));
    w.announces(("PATCH", &uri, &w.admin), off, &[updated], channel)
        .await;
}

#[tokio::test]
async fn leaving_a_group_is_announced_before_the_leaver_is_off_the_call() {
    let w = world().await;
    let (channel, alice) = w.group().await;
    let uri = format!("/dms/groups/{channel}/leave");
    w.announces(
        ("POST", &uri, &alice),
        None,
        &[dm_changed, dm_left],
        channel,
    )
    .await;
}

#[tokio::test]
async fn a_deleted_group_is_announced_before_its_call_has_ended() {
    let w = world().await;
    let (channel, alice) = w.group().await;
    let uri = format!("/dms/groups/{channel}");
    w.announces(("DELETE", &uri, &alice), None, &[deleted], channel)
        .await;
}
