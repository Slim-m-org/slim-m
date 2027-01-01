// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The space export: an administrator's archive of the community, with no
//! direct messages, deleted content or credentials, written as a stream.

use axum::http::StatusCode;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::NewMessage;

use crate::support;
use support::app::general_channel_id;
use support::exports::{account, upload_png, world};

const DM_SECRET: &str = "ALICE-TO-BOB-DM-SECRET";

fn user_id(id: &str) -> UserId {
    UserId(id.parse().unwrap())
}

#[tokio::test]
async fn a_space_export_holds_the_community_and_none_of_the_private_parts() {
    let (store, _guard) = support::new_store("slimm-export-space-contents").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let (bob, bob_id) = account(&store, "bob").await;
    let general = general_channel_id(&store).await;
    w.send(&alice, &general, "hello everyone").await;
    let gone = w.send(&bob, &general, "bob will delete this").await;
    w.send(&bob, &general, "bob stays").await;
    let (_, dm) = w
        .call("POST", &format!("/dms/{bob_id}"), &alice, None)
        .await;
    w.send(&alice, dm["channel_id"].as_str().unwrap(), DM_SECRET)
        .await;
    let uri = format!(
        "/channels/{general}/messages/{}",
        gone["id"].as_str().unwrap()
    );
    assert!(w.call("DELETE", &uri, &bob, None).await.0.is_success());

    let archive = w.archive(&alice, "space").await;

    let messages = archive.lines(&format!("channels/{general}/messages.jsonl"));
    let mut texts: Vec<&str> = messages
        .iter()
        .map(|m| m["content"].as_str().unwrap())
        .collect();
    texts.sort_unstable();
    assert_eq!(texts, ["bob stays", "hello everyone"]);
    assert!(!archive.contains(DM_SECRET), "a direct message leaked");
    assert!(!archive.contains("bob will delete this"));
    for secret in ["$argon2", "password_hash", alice.as_str(), bob.as_str()] {
        assert!(
            !archive.contains(secret),
            "{secret} leaked into the archive"
        );
    }
    let channels = archive.lines("channels.jsonl");
    assert!(channels.iter().all(|c| c["kind"] != "dm"));
    assert_eq!(archive.lines("members.jsonl").len(), 2);
    assert_eq!(archive.json("manifest.json")["kind"], "space");
}

#[tokio::test]
async fn a_deleted_account_is_gone_from_members_and_authorship() {
    let (store, _guard) = support::new_store("slimm-export-space-erased").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let (bob, bob_id) = account(&store, "bob").await;
    let general = general_channel_id(&store).await;
    w.send(&bob, &general, "said before leaving").await;
    store.delete_account(user_id(&bob_id)).await.unwrap();

    let archive = w.archive(&alice, "space").await;

    let messages = archive.lines(&format!("channels/{general}/messages.jsonl"));
    assert_eq!(messages[0]["content"], "said before leaving");
    assert!(messages[0]["author_id"].is_null());
    assert!(!archive.contains(&bob_id));
    assert_eq!(archive.lines("members.jsonl").len(), 1);
}

#[tokio::test]
async fn only_an_administrator_may_export_the_space() {
    let (store, _guard) = support::new_store("slimm-export-space-permission").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let (bob, bob_id) = account(&store, "bob").await;
    let manager = store
        .create_role("manager", Permissions::MANAGE_SERVER, false)
        .await
        .unwrap();
    store.assign_role(user_id(&bob_id), manager).await.unwrap();

    let (as_member, _) = w.start(&bob, "space").await;
    let (as_admin, _) = w.start(&alice, "space").await;

    assert_eq!(
        as_member,
        StatusCode::FORBIDDEN,
        "MANAGE_SERVER must not be enough"
    );
    assert_eq!(as_admin, StatusCode::ACCEPTED);
}

#[tokio::test]
async fn starting_and_downloading_a_space_export_are_audited() {
    let (store, _guard) = support::new_store("slimm-export-space-audit").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let job = w.export(&alice, "space").await;
    let id = job["id"].as_str().unwrap();
    assert_eq!(w.download(&alice, id).await.0, StatusCode::OK);

    let (_, log) = w.call("GET", "/space/audit-log", &alice, None).await;

    let actions: Vec<&str> = log
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["action"].as_str().unwrap())
        .collect();
    assert!(actions.contains(&"space.export"), "{actions:?}");
    assert!(actions.contains(&"space.export_download"), "{actions:?}");
}

#[tokio::test]
async fn a_long_channel_streams_through_and_progress_reaches_the_total() {
    let (store, _guard) = support::new_store("slimm-export-space-long").await;
    let w = world(store.clone());
    let (alice, alice_id) = account(&store, "alice").await;
    let general = general_channel_id(&store).await;
    // More than the row buffer between the reader and the writer.
    for n in 0..600 {
        let content = format!("message {n}");
        let message = NewMessage::plain(
            ChannelId(general.parse().unwrap()),
            user_id(&alice_id),
            MessageId::generate(),
            &content,
        );
        store.send_message(message).await.unwrap();
    }

    let job = w.export(&alice, "space").await;

    assert_eq!(job["status"], "ready");
    assert_eq!(job["processed"], job["total"]);
    assert_eq!(job["total"], 600);
    let (_, bytes) = w.download(&alice, job["id"].as_str().unwrap()).await;
    let archive = support::exports::Archive::parse(&bytes);
    let lines = archive.lines(&format!("channels/{general}/messages.jsonl"));
    assert_eq!(lines.len(), 600);
    assert_eq!(lines[599]["content"], "message 599");
}

#[tokio::test]
async fn a_space_export_holds_its_soundboard_clips_and_their_bytes() {
    let (store, _guard) = support::new_store("slimm-export-space-soundboard").await;
    let w = world(store.clone());
    let (alice, alice_id) = account(&store, "alice").await;
    let sha = upload_png(&w, &alice).await;
    let bytes: Vec<u8> = (0..sha.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&sha[i..i + 2], 16).unwrap())
        .collect();
    let clip = slimm_server::ids::SoundClipId(uuid::Uuid::now_v7());
    store
        .create_sound_clip(clip, "airhorn", None, &bytes, 1200, user_id(&alice_id))
        .await
        .unwrap()
        .unwrap();

    let archive = w.archive(&alice, "space").await;

    let clips = archive.lines("soundboard.jsonl");
    assert_eq!(clips.len(), 1);
    assert_eq!(clips[0]["id"], clip.to_string());
    assert_eq!(clips[0]["name"], "airhorn");
    assert_eq!(clips[0]["sha256"], sha.as_str());
    assert_eq!(clips[0]["duration_ms"], 1200);
    let index = archive.lines("attachments.jsonl");
    assert!(index.iter().any(|a| a["sha256"] == sha.as_str()));
    assert!(archive.entries.contains_key(&format!("attachments/{sha}")));
}

#[tokio::test]
async fn a_message_is_exported_with_the_name_it_was_posted_under() {
    let (store, _guard) = support::new_store("slimm-export-space-posted-as").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let general = general_channel_id(&store).await;
    w.send(&alice, &general, "a person").await;
    let new = Some(serde_json::json!({"username": "claude"}));
    let (_, bot) = w.call("POST", "/bots", &alice, new).await;
    let body = serde_json::json!({
        "id": uuid::Uuid::now_v7(), "content": "an agent", "agent_name": "reviewer",
    });
    let path = format!("/channels/{general}/messages");
    let token = bot["token"].as_str().unwrap();
    let (status, _) = w.call("POST", &path, token, Some(body)).await;
    assert_eq!(status, StatusCode::OK);

    let archive = w.archive(&alice, "space").await;

    let messages = archive.lines(&format!("channels/{general}/messages.jsonl"));
    assert!(messages[0]["posted_as"].is_null());
    assert_eq!(messages[1]["posted_as"], "reviewer");
    assert_eq!(messages[1]["author_id"], bot["bot"]["user_id"]);
}

#[tokio::test]
async fn a_video_is_exported_with_the_size_it_is_shown_at_and_a_picture_without() {
    let (store, _guard) = support::new_store("slimm-export-space-video").await;
    let w = world(store.clone());
    let (alice, _) = account(&store, "alice").await;
    let general = general_channel_id(&store).await;
    let clip = support::video_files::phone_video();
    let clip = support::exports::upload(&w, &alice, "clip.mp4", clip).await;
    let files = [clip, upload_png(&w, &alice).await];
    let path = format!("/channels/{general}/messages");
    let new = Some(serde_json::json!({
        "id": uuid::Uuid::now_v7(), "content": "look", "attachment_ids": files,
    }));
    let (status, _) = w.call("POST", &path, &alice, new).await;
    assert!(status.is_success());

    let archive = w.archive(&alice, "space").await;

    let messages = archive.lines(&format!("channels/{general}/messages.jsonl"));
    let find = |name: &str| {
        let mut all = messages[0]["attachments"].as_array().unwrap().iter();
        all.find(|file| file["filename"] == name).unwrap().clone()
    };
    let (clip, picture) = (find("clip.mp4"), find("pixel.png"));
    assert_eq!(
        (&clip["width"], &clip["height"]),
        (&1080.into(), &1920.into())
    );
    assert_eq!(clip["spoiler"], false);
    assert!(picture.get("width").is_none(), "{picture}");
}
