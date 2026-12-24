// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sender whose own messages keep each other waiting is told to slow down
//! (decision 0100): sending a lot at once is no way past a filter, and costs
//! nobody else their message.

use std::sync::Arc;
use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::permissions::Permissions;

use super::module_hooks_write_paths::{create_poll, poll};
use crate::support;
use support::module_hooks_world::{
    HookModule, NEARLY_ALL_FUEL, answering, hold_threads, interceptor, permission_hook,
    starvable_runtime, when_sent, when_sent_after, when_sent_turning,
};
use support::module_world::{Install, World, post_request, world};
use support::wasm_fixtures::host_call_loop_wasm;

const SEND: &str = "message.pre_send";
const BANNED: &str = "badword";
/// Turns of a bare loop: about 100 ms in a build without optimisation, so one poll is well inside its
/// time and all of them together are not.
const SLOW_TURNS: u32 = 180_000;

async fn general(w: &World) -> ChannelId {
    w.store.create_channel("general", "text").await.unwrap().id
}

async fn member(w: &World, name: &str) -> String {
    let user = w.store.create_user(name, name).await.unwrap();
    let session = w.store.open_session(user.id, "phone").await.unwrap();
    session.access_token
}

fn message(content: &str) -> Value {
    json!({ "id": MessageId::generate().to_string(), "content": content })
}

/// Two hooks a message passes one after the other, the second one masking.
async fn install_two_hooks(w: &World) {
    w.install_hook_module(HookModule {
        id: "gate",
        wasm: answering(&json!({ "allow": true })),
        hooks: vec![
            permission_hook("message.send"),
            permission_hook("reaction.add"),
        ],
    })
    .await;
    w.install_hook_module(HookModule {
        id: "masker",
        wasm: when_sent(BANNED, &json!({ "content": "masked" }), &json!({})),
        hooks: vec![interceptor(SEND, "rewrite", &["content"])],
    })
    .await;
}

/// A filter that takes nearly all its fuel over each text and lets it pass.
async fn install_slow_allower(w: &World) {
    let allow = json!({ "action": "allow" });
    w.install_hook_module(HookModule {
        id: "slow",
        wasm: when_sent_after(NEARLY_ALL_FUEL, BANNED, &allow, &allow),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
}

async fn soon() {
    tokio::time::sleep(Duration::from_millis(100)).await;
}

#[test]
fn a_third_text_beside_two_slow_ones_is_refused_and_arrives_checked_after_the_wait() {
    starvable_runtime(2).block_on(async {
        let w = Arc::new(world("slimm-share-third").await);
        let channel = general(&w).await;
        install_two_hooks(&w).await;
        let other = member(&w, "ola").await;
        let may_react = Permissions::ADD_REACTIONS;
        let role = w.store.create_role("reacts", may_react, false).await;
        w.store.assign_role(w.user.id, role.unwrap()).await.unwrap();
        let (_, first) = w.say(channel, "hello").await;
        let uri = format!("/channels/{channel}/messages");
        let react = format!(
            "/messages/{}/reactions/%F0%9F%91%8D",
            first["id"].as_str().unwrap()
        );

        let held = hold_threads(2).await;
        let slow: Vec<_> = (0..2)
            .map(|_| {
                let w = Arc::clone(&w);
                tokio::spawn(async move { w.say(channel, BANNED).await })
            })
            .collect();
        soon().await;
        let third = message(BANNED);
        let to = ("POST", uri.as_str());
        let ((status, body), reaction, theirs) = tokio::join!(
            w.answer_to(&w.token, to, third.clone()),
            w.answer_to(&w.token, ("PUT", &react), json!({})),
            w.answer_to(&other, to, message("hi")),
        );
        assert_eq!(status, 429, "{body}");
        let wait = body["retry_after_seconds"].as_u64().unwrap();
        assert!((1..=5).contains(&wait), "{wait}");
        assert_eq!(reaction.0, 429, "{}", reaction.1);
        assert_eq!(theirs.0, 200, "somebody else only waits: {}", theirs.1);

        drop(held);
        tokio::time::sleep(Duration::from_secs(wait)).await;
        let (status, body) = w.answer_to(&w.token, to, third).await;
        assert_eq!(status, 200, "{body}");
        assert_eq!(body["content"], "masked");
        for send in slow {
            assert_eq!(send.await.unwrap().0, 200);
        }
    });
}

#[tokio::test(flavor = "multi_thread")]
async fn many_long_messages_at_once_get_no_word_past_a_slow_filter() {
    let w = world("slimm-share-burst").await;
    let channel = general(&w).await;
    let reject = json!({ "action": "reject", "reason": "that word" });
    w.install_hook_module(HookModule {
        id: "blocker",
        wasm: when_sent_turning(SLOW_TURNS, BANNED, &reject, &json!({ "action": "allow" })),
        hooks: vec![interceptor(SEND, "reject", &["content"])],
    })
    .await;
    let options = ["one", "two", "three", BANNED];
    let polls = (0..28).map(|n| {
        let body = poll(&format!("poll {n}"), &format!("which {n}?"), &options);
        create_poll(&w, channel, body)
    });
    let answers = futures_util::future::join_all(polls).await;
    let mut refused = [0, 0];
    for (status, body) in answers {
        match status {
            403 => refused[0] += 1,
            429 => refused[1] += 1,
            _ => panic!("{status} {body}"),
        }
    }
    assert!(refused[0] > 0, "some were checked: {refused:?}");
    assert!(w.list_messages_json(channel).await.is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_typing_one_message_after_another_never_meets_the_limit() {
    let w = world("slimm-share-typing").await;
    let channel = general(&w).await;
    install_slow_allower(&w).await;
    let uri = format!("/channels/{channel}/messages");
    for n in 0..12 {
        // A lost answer: the app sends the same message again while the first is still on its way.
        let body = message(&format!("message {n}"));
        let to = ("POST", uri.as_str());
        let again = w.answer_to(&w.token, to, body.clone());
        let (first, again) = tokio::join!(w.answer_to(&w.token, to, body), again);
        assert_eq!((first.0, again.0), (200, 200), "{} {}", first.1, again.1);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_modules_post_behind_its_members_own_messages_hears_that_the_host_is_busy() {
    let w = world("slimm-share-post").await;
    let channel = general(&w).await;
    let post = post_request(&channel.to_string(), "from a module");
    w.install(Install {
        id: "poster",
        wasm: host_call_loop_wasm(&post, 1),
        declared: &["message.post"],
        approved_host: &["message.post"],
    })
    .await;
    install_slow_allower(&w).await;
    let options: Vec<_> = (0..10).map(|n| format!("option {n}")).collect();
    let options: Vec<_> = options.iter().map(String::as_str).collect();
    let polls = (0..12).map(|n| {
        let body = poll(&format!("poll {n}"), "which?", &options);
        create_poll(&w, channel, body)
    });
    let run = async {
        soon().await;
        w.run_in("poster", Some(channel)).await
    };
    let (_, answer) = tokio::join!(futures_util::future::join_all(polls), run);
    assert!(answer.to_string().contains("busy"), "{answer}");
}
