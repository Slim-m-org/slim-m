// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What being let into a private thread, being locked out of it and being banned do, and that
//! very many of them stand in nobody's way.

use serde_json::json;
use slimm_server::hub::{Event, Hub};
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;
use slimm_server::store::ThreadPatch;
use uuid::Uuid;

use super::private_threads::{Desk, id};
use crate::support::app::TestApp;

/// The next change of who sees a channel, if there is one.
fn sight(events: &mut tokio::sync::broadcast::Receiver<Event>) -> Option<(ChannelId, usize)> {
    while let Ok(event) = events.try_recv() {
        if let Event::OverwriteChanged {
            channel_id,
            previously_visible_to,
        } = event
        {
            return Some((channel_id, previously_visible_to.len()));
        }
    }
    None
}

#[tokio::test]
async fn who_is_let_in_or_taken_out_is_told_that_they_see_other_channels() {
    let hub = Hub::new();
    let mut events = hub.subscribe();
    let app = TestApp::start_with("private-reach-told", |state| state.hub(hub)).await;
    let desk = Desk::open_in(app).await;
    let (admin, member) = (&desk.app.admin.token, desk.app.member.id);
    let thread = id(&desk.thread);
    assert_eq!(sight(&mut events), None);
    assert_eq!(desk.member(admin, "PUT", member).await, 204);
    assert_eq!(sight(&mut events), Some((thread, 0)));
    assert_eq!(desk.member(admin, "DELETE", member).await, 204);
    assert_eq!(sight(&mut events), Some((thread, 1)));
}

#[tokio::test]
async fn a_locked_one_takes_words_from_managers_only() {
    let desk = Desk::open("private-reach-lock").await;
    let (admin, member) = (&desk.app.admin, desk.app.member.id);
    assert_eq!(desk.member(&admin.token, "PUT", member).await, 204);
    let (store, thread) = (&desk.app.store, id(&desk.thread));
    let both = [admin.id, member];
    let writers = || store.holders_among(thread, &both, Permissions::SEND_MESSAGES);
    assert_eq!(writers().await.unwrap().len(), 2);
    let shut = ThreadPatch {
        locked: Some(true),
        ..ThreadPatch::default()
    };
    let turn = store.turn().await.unwrap();
    let shut = store.edit_thread(turn, thread, shut).await;
    assert_eq!(shut.unwrap(), Ok(true));
    assert_eq!(writers().await.unwrap(), [admin.id]);
    assert_eq!(store.viewers_among(thread, &both).await.unwrap().len(), 2);
}

/// No way leads to one, but its rows would let everybody in who sees the channel above.
#[tokio::test]
async fn a_thread_of_a_message_in_a_private_one_shows_nobody_anything() {
    let desk = Desk::open("private-reach-nested").await;
    let (admin, member) = (&desk.app.admin.token, desk.app.member.id);
    let message = Uuid::now_v7();
    let path = format!("/channels/{}/messages", desk.thread);
    let body = Some(json!({"id": message, "content": "hello"}));
    assert_eq!(desk.ask(admin, "POST", &path, body).await.0, 200);
    let nested = ChannelId::generate();
    let row = "INSERT INTO channels (id, name, kind, position, created_at, parent_message_id)
               VALUES (?, 'nested', 'text', 1, 1, ?)";
    let row = sqlx::query(row).bind(nested).bind(message);
    row.execute(&desk.app.pool).await.unwrap();
    let held = desk.app.store.permissions_in_channel(member, nested).await;
    assert_eq!(held.unwrap(), Permissions::NONE);
}

#[tokio::test]
async fn a_ban_ends_the_membership_for_good() {
    let desk = Desk::open("private-reach-ban").await;
    let (admin, member) = (&desk.app.admin.token, desk.app.member.id);
    assert_eq!(desk.member(admin, "PUT", member).await, 204);
    let ban = format!("/members/{member}/removal");
    assert!(desk.ask(admin, "PUT", &ban, Some(json!({}))).await.0 < 300);
    let people = format!("/channels/{}/thread-members", desk.thread);
    let (_, listed) = desk.ask(admin, "GET", &people, None).await;
    assert_eq!(listed.as_array().unwrap().len(), 1);
    assert!(desk.ask(admin, "DELETE", &ban, None).await.0 < 300);
    let held = desk
        .app
        .store
        .permissions_in_channel(member, id(&desk.thread));
    assert_eq!(held.await.unwrap(), Permissions::NONE);
}

/// More than a query takes values. The server lets nobody start that many any more.
#[tokio::test]
async fn very_many_of_them_keep_nobody_from_the_channels() {
    let desk = Desk::open("private-reach-many").await;
    let rows = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 40000)
                INSERT INTO channels (id, name, kind, position, created_at, private_under)
                SELECT randomblob(16), 't' || i, 'text', 1, 1, ? FROM n";
    let rows = sqlx::query(rows).bind(id(&desk.under));
    rows.execute(&desk.app.pool).await.unwrap();
    let ids = "INSERT INTO private_threads (channel_id)
               SELECT id FROM channels c WHERE private_under IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM private_threads p WHERE p.channel_id = c.id)";
    sqlx::query(ids).execute(&desk.app.pool).await.unwrap();
    let member = &desk.app.member;
    let (status, all) = desk.ask(&member.token, "GET", "/channels", None).await;
    assert_eq!((status, all.as_array().unwrap().len()), (200, 2));
    let store = &desk.app.store;
    let all = store.list_channels().await.unwrap();
    let shared = store.shared_overwrites(&all).await.unwrap();
    assert_eq!(
        store.visible_among(member.id, &shared).await.unwrap().len(),
        2
    );
    let ids: Vec<_> = all.iter().map(|one| one.id).collect();
    let held = store
        .permissions_in_channels(member.id, &ids)
        .await
        .unwrap();
    assert_eq!(held.len(), ids.len());
}
