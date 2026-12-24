// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The events add-on API 5 added (decision 0109): edits, voice participants,
//! screen shares, role changes, poll tallies and who reacted.

use std::sync::Arc;

use axum::body::Body;
use axum::http::Request;
use serde_json::{Value, json};
use slimm_server::http::spawn_module_events;
use slimm_server::hub::{Event, MessageEvent, ReactionChange, ReactionMoved};
use slimm_server::ids::{ChannelId, MessageId, RoleId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::presence::Visibility;
use slimm_server::store::Runoff;
use tower::ServiceExt;

use crate::support;
use support::module_events_world::EventModule;
use support::module_world::{World, world};
use support::wait::wait_for;
use support::wasm_fixtures::event_recorder_wasm;

const NEW_EVENTS: [&str; 8] = [
    "message.edited",
    "voice.participant.joined",
    "voice.participant.left",
    "voice.screen_share.changed",
    "voice.session.closed",
    "member.roles.changed",
    "poll.voted",
    "reaction.changed",
];

async fn listener(w: &World) -> UserId {
    w.install_event_module(EventModule {
        id: "listener",
        wasm: event_recorder_wasm(),
        subscribes: &NEW_EVENTS,
        approved: &["events", "kv.store"],
    })
    .await
}

async fn send(w: &World, method: &str, uri: &str, body: Value) -> Value {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {}", w.token))
        .header("content-type", "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let response = w.router.clone().oneshot(request).await.unwrap();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    serde_json::from_slice(&bytes).unwrap_or(Value::Null)
}

async fn recorded_of(w: &World, kind: &str, count: usize) -> Vec<Value> {
    wait_for(&format!("{count} {kind} event(s)"), || async {
        let all = w.recorded_events("listener").await;
        let of_kind: Vec<Value> = all.into_iter().filter(|e| e["event"] == kind).collect();
        (of_kind.len() >= count).then_some(of_kind)
    })
    .await
}

async fn settle() {
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
}

async fn count_of(w: &World, kind: &str) -> usize {
    let all = w.recorded_events("listener").await;
    all.iter().filter(|e| e["event"] == kind).count()
}

fn reacted(
    (channel, message): (ChannelId, MessageId),
    who: &[(&str, &[UserId])],
    moved: (UserId, bool),
) -> Event {
    let reactors = who
        .iter()
        .map(|(emoji, users)| {
            (
                (*emoji).to_owned(),
                users.iter().map(|u| (*u, 1_i64)).collect(),
            )
        })
        .collect();
    Event::Message(MessageEvent::ReactionsChanged {
        channel_id: channel,
        message_id: message,
        reactors: Arc::new(reactors),
        imported: std::sync::Arc::default(),
        moved: Some(Arc::new(ReactionChange::One(ReactionMoved {
            emoji: "a".to_owned(),
            user_id: moved.0,
            added: moved.1,
        }))),
        version: 1,
    })
}

#[tokio::test]
async fn an_edit_arrives_with_the_new_text_and_an_own_edit_does_not() {
    let w = world("slimm-modevents-edit").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let general = w.store.create_channel("general", "text").await.unwrap();
    let id = MessageId::generate();
    let uri = format!("/channels/{}/messages", general.id);
    send(
        &w,
        "POST",
        &uri,
        json!({"id": id.to_string(), "content": "first"}),
    )
    .await;
    send(
        &w,
        "PATCH",
        &format!("{uri}/{id}"),
        json!({"content": "second"}),
    )
    .await;

    let edited = &recorded_of(&w, "message.edited", 1).await[0];
    assert!(
        edited["id"]
            .as_str()
            .unwrap()
            .starts_with(&format!("message-edit:{id}:"))
    );
    assert_eq!(edited["data"]["message_id"], json!(id.to_string()));
    assert_eq!(edited["data"]["channel_id"], json!(general.id.to_string()));
    assert_eq!(edited["data"]["author_id"], json!(w.user.id.to_string()));
    assert_eq!(edited["data"]["content"], json!("second"));
    assert_eq!(edited["data"]["is_bot"], json!(false));
    assert_eq!(edited["data"]["edited_at_ms"], edited["at_ms"]);
    assert_eq!(edited["$slim"], json!("event/1"));
}

#[tokio::test]
async fn voice_events_name_the_participant_and_skip_a_hidden_one() {
    let w = world("slimm-modevents-voice").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let room = w.store.create_channel("room", "voice").await.unwrap();
    let visible = w.store.create_user("vis", "Vis").await.unwrap().id;
    let hidden = w.store.create_user("hid", "Hid").await.unwrap().id;
    w.store
        .set_presence_visibility(hidden, Visibility::Hidden)
        .await
        .unwrap();

    let voice = |user| Event::VoiceParticipantJoined {
        channel_id: room.id,
        user_id: user,
    };
    w.hub.publish(voice(hidden));
    w.hub.publish(Event::VoiceScreenShareChanged {
        channel_id: room.id,
        user_id: hidden,
        is_sharing_screen: true,
    });
    w.hub.publish(voice(visible));
    w.hub.publish(Event::VoiceScreenShareChanged {
        channel_id: room.id,
        user_id: visible,
        is_sharing_screen: true,
    });
    w.hub.publish(Event::VoiceParticipantLeft {
        channel_id: room.id,
        user_id: visible,
    });

    let joined = &recorded_of(&w, "voice.participant.joined", 1).await[0];
    assert_eq!(
        joined["data"],
        json!({"channel_id": room.id.to_string(), "user_id": visible.to_string()})
    );
    let shared = &recorded_of(&w, "voice.screen_share.changed", 1).await[0];
    assert_eq!(
        shared["data"],
        json!({"channel_id": room.id.to_string(), "user_id": visible.to_string(), "sharing": true})
    );
    let left = &recorded_of(&w, "voice.participant.left", 1).await[0];
    assert_eq!(left["data"]["user_id"], json!(visible.to_string()));
    settle().await;
    assert_eq!(count_of(&w, "voice.participant.joined").await, 1);
    assert_eq!(count_of(&w, "voice.screen_share.changed").await, 1);
}

#[tokio::test]
async fn a_closed_voice_session_is_skipped_for_a_hidden_member() {
    let w = world("slimm-modevents-session-hidden").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let room = w.store.create_channel("room", "voice").await.unwrap();
    let visible = w.store.create_user("vis", "Vis").await.unwrap().id;
    let hidden = w.store.create_user("hid", "Hid").await.unwrap().id;
    w.store
        .set_presence_visibility(hidden, Visibility::Hidden)
        .await
        .unwrap();
    let closed = |session_id, user_id| Event::VoiceSessionClosed {
        session_id,
        user_id,
        channel_id: room.id,
        joined_at_ms: 1_000,
        left_at_ms: 2_000,
        alone_ms: 0,
    };
    w.hub.publish(closed(1, hidden));
    w.hub.publish(closed(2, visible));

    let seen = &recorded_of(&w, "voice.session.closed", 1).await[0];
    assert_eq!(seen["data"]["user_id"], json!(visible.to_string()));
    settle().await;
    assert_eq!(count_of(&w, "voice.session.closed").await, 1);
}

#[tokio::test]
async fn a_role_change_names_the_member_the_role_and_the_direction() {
    let w = world("slimm-modevents-roles").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let (member, role) = (UserId::generate(), RoleId::generate());
    for granted in [true, false] {
        w.hub.publish(Event::MemberRoleChanged {
            user_id: member,
            role_id: role,
            granted,
            role_name: Some("Mods".to_owned()),
        });
    }
    let mut seen = recorded_of(&w, "member.roles.changed", 2).await;
    // Two events in one millisecond tie on `at_ms`, so the recorded order says nothing about delivery.
    seen.sort_by_key(|e| e["data"]["granted"] != json!(true));
    let data = |granted| {
        json!({"user_id": member.to_string(), "role_id": role.to_string(),
               "granted": granted, "role_name": "Mods"})
    };
    assert_eq!(seen[0]["data"], data(true));
    assert_eq!(seen[1]["data"], data(false));
}

#[tokio::test]
async fn a_poll_vote_carries_the_tally_and_no_voter() {
    let w = world("slimm-modevents-poll").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let general = w.store.create_channel("general", "text").await.unwrap();
    let message = MessageId::generate();
    let vote = |runoff| {
        Event::Message(MessageEvent::PollVoted {
            channel_id: general.id,
            message_id: message,
            options: vec![(0, 2), (1, 1)],
            runoff,
            version: 1,
            cast: None,
            ended_at: None,
        })
    };
    w.hub.publish(vote(None));
    w.hub.publish(vote(Some(Runoff {
        rounds: vec![],
        winner: Some(0),
    })));

    let mut seen = recorded_of(&w, "poll.voted", 2).await;
    seen.sort_by_key(|e| e["data"]["ranked"] == json!(true));
    let base = |ranked: bool, winner: Value| {
        json!({"message_id": message.to_string(), "channel_id": general.id.to_string(),
            "options": [{"position": 0, "votes": 2}, {"position": 1, "votes": 1}],
            "ranked": ranked, "winner": winner})
    };
    assert_eq!(seen[0]["data"], base(false, Value::Null));
    assert_eq!(seen[1]["data"], base(true, json!(0)));
}

#[tokio::test]
async fn a_reaction_names_who_moved_and_a_blocked_reactor_is_not_heard() {
    let w = world("slimm-modevents-reactor").await;
    let _consumer = spawn_module_events(w.state.clone());
    let bot = listener(&w).await;
    let general = w.store.create_channel("general", "text").await.unwrap();
    let message = MessageId::generate();
    let ann = w.store.create_user("ann", "Ann").await.unwrap().id;
    let bob = w.store.create_user("bob", "Bob").await.unwrap().id;
    w.store.block_user(bot, bob).await.unwrap();

    let at = (general.id, message);
    w.hub.publish(reacted(at, &[("a", &[ann])], (ann, true)));
    w.hub
        .publish(reacted(at, &[("a", &[ann, bob])], (bob, true)));
    w.hub.publish(reacted(at, &[("a", &[ann])], (bob, false)));
    w.hub.publish(reacted(at, &[("a", &[bob])], (ann, false)));

    let seen = recorded_of(&w, "reaction.changed", 2).await;
    settle().await;
    let seen = if seen.len() == 2 {
        seen
    } else {
        recorded_of(&w, "reaction.changed", 2).await
    };
    let mut moves: Vec<(String, bool, i64)> = seen
        .iter()
        .map(|e| {
            (
                e["data"]["user_id"].as_str().unwrap().to_owned(),
                e["data"]["added"].as_bool().unwrap(),
                e["data"]["count"].as_i64().unwrap(),
            )
        })
        .collect();
    moves.sort_by_key(|(_, added, _)| !added);
    assert_eq!(
        moves,
        vec![(ann.to_string(), true, 1), (ann.to_string(), false, 1)]
    );
    assert_eq!(seen[0]["data"]["emoji"], json!("a"));
}

const THUMBS_UP: &str = "\u{1F44D}";
const THUMBS_UP_PATH: &str = "%F0%9F%91%8D";

/// A message in `#general` that three other members reacted to before the consumer ever saw it.
async fn message_with_prior_reactors(w: &World) -> (MessageId, String) {
    let general = w.store.create_channel("general", "text").await.unwrap();
    let allow = Permissions::ADD_REACTIONS;
    w.store
        .set_role_overwrite(general.id, w.everyone, allow, Permissions::NONE)
        .await
        .unwrap();
    let message = MessageId::generate();
    let uri = format!("/channels/{}/messages", general.id);
    send(
        w,
        "POST",
        &uri,
        json!({"id": message.to_string(), "content": "old"}),
    )
    .await;
    for name in ["ann", "bob", "cat"] {
        let user = w.store.create_user(name, name).await.unwrap().id;
        w.store
            .add_reaction(message, user, THUMBS_UP)
            .await
            .unwrap();
    }
    (
        message,
        format!("/messages/{message}/reactions/{THUMBS_UP_PATH}"),
    )
}

#[tokio::test]
async fn the_first_reaction_on_an_old_message_reports_only_who_moved() {
    let w = world("slimm-modevents-cold-add").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let (_message, react) = message_with_prior_reactors(&w).await;

    send(&w, "PUT", &react, json!(null)).await;

    let seen = recorded_of(&w, "reaction.changed", 1).await;
    settle().await;
    assert_eq!(count_of(&w, "reaction.changed").await, 1);
    assert_eq!(seen[0]["data"]["user_id"], json!(w.user.id.to_string()));
    assert_eq!(seen[0]["data"]["added"], json!(true));
    assert_eq!(seen[0]["data"]["count"], json!(4));
}

#[tokio::test]
async fn taking_back_a_reaction_on_an_old_message_reports_the_removal() {
    let w = world("slimm-modevents-cold-remove").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let (message, react) = message_with_prior_reactors(&w).await;
    w.store
        .add_reaction(message, w.user.id, THUMBS_UP)
        .await
        .unwrap();

    send(&w, "DELETE", &react, json!(null)).await;

    let seen = recorded_of(&w, "reaction.changed", 1).await;
    settle().await;
    assert_eq!(count_of(&w, "reaction.changed").await, 1);
    assert_eq!(seen[0]["data"]["user_id"], json!(w.user.id.to_string()));
    assert_eq!(seen[0]["data"]["added"], json!(false));
    assert_eq!(seen[0]["data"]["count"], json!(3));
}

#[tokio::test]
async fn repeating_a_reaction_or_removing_one_that_is_not_there_reports_nothing() {
    let w = world("slimm-modevents-noop").await;
    let _consumer = spawn_module_events(w.state.clone());
    listener(&w).await;
    let (_message, react) = message_with_prior_reactors(&w).await;

    send(&w, "DELETE", &react, json!(null)).await;
    send(&w, "PUT", &react, json!(null)).await;
    send(&w, "PUT", &react, json!(null)).await;

    recorded_of(&w, "reaction.changed", 1).await;
    settle().await;
    assert_eq!(count_of(&w, "reaction.changed").await, 1);
}
