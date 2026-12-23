// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is told that a lobby's overwrites changed, when one of its rooms has rows of its own.

use serde_json::json;
use slimm_server::hub::{Event, Hub};
use slimm_server::permissions::Permissions;

use crate::support::app::{TestApp, register_id};

/// The change copies the lobby's rows over the room's, so whoever saw the room only by a row of
/// its own stops seeing it, and has to be told.
#[tokio::test]
async fn who_saw_a_room_by_its_own_row_is_told_when_the_lobbys_change() {
    let hub = Hub::new();
    let app = TestApp::start_with("overwrites-of-rooms", |state| state.hub(hub.clone())).await;
    let (store, admin) = (&app.store, &app.admin);
    let view = Permissions::VIEW_CHANNEL.bits();
    let lobby = store.create_channel("lobby", "voice").await.unwrap();
    let (_, roles) = app.call("GET", "/roles", &admin.token, None).await;
    let mut roles = roles.as_array().unwrap().iter();
    let everyone = roles.find(|role| role["is_everyone"] == true).unwrap();
    let everyone = everyone["id"].as_str().unwrap();
    let put = async |channel: String, row: String, body| {
        let path = format!("/channels/{channel}/overwrites/{row}");
        let done = app.call("PUT", &path, &admin.token, Some(body)).await;
        assert!(done.0.is_success(), "{done:?}");
    };
    let hidden = json!({"allow": 0, "deny": view});
    let shown = json!({"allow": view, "deny": 0});
    put(lobby.id.to_string(), format!("role/{everyone}"), hidden).await;
    let (room, _) = store
        .open_voice_room(&lobby, admin.id, "a room")
        .await
        .unwrap();
    let member = app.member.id;
    // The API refuses it today, so this stands for a row from before that.
    let own = (Permissions::VIEW_CHANNEL, Permissions::NONE);
    let own = store.set_member_overwrite(room.id, member, own.0, own.1);
    own.await.unwrap();
    let seeing = store.viewers_among(room.id, &[member]).await.unwrap();
    assert_eq!(seeing, [member]);

    let other = register_id(store, "other").await;
    let mut events = hub.subscribe();
    put(lobby.id.to_string(), format!("member/{other}"), shown).await;
    let told = std::iter::from_fn(|| events.try_recv().ok()).find_map(|event| match event {
        Event::OverwriteChanged {
            channel_id,
            previously_visible_to,
        } if channel_id == room.id => Some(previously_visible_to),
        _ => None,
    });
    assert_eq!(*told.unwrap(), [admin.id, member]);
    let seeing = store.viewers_among(room.id, &[member]).await.unwrap();
    assert_eq!(seeing, []);
}
