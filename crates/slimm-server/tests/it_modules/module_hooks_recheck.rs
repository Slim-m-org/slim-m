// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Hooks can hold a write up for seconds (decision 0100). Somebody removed or
//! timed out in that time gets nothing stored, on any path, and a module's post
//! is dropped once the run that asked for it is over.

use std::time::Duration;

use serde_json::json;
use slimm_server::ids::{ChannelId, MessageId, UserId};
use slimm_server::permissions::Permissions;

use super::module_hooks_write_paths::{bot, buttons, create_poll, launch, poll, webhook};
use crate::support;
use support::module_hooks_world::{
    HookModule, answering, hold_threads, install_surface_app, interceptor, starvable_runtime,
};
use support::module_world::{Install, World, post_request, world};
use support::wasm_fixtures::host_call_loop_wasm;

/// Threads the runtime has; a module's own run needs one while its post waits for another.
const THREADS: usize = 2;
const IN_2100: i64 = 4_102_444_800_000;

async fn general(w: &World) -> ChannelId {
    w.store.create_channel("general", "text").await.unwrap().id
}

async fn allow_everything(w: &World) {
    w.install_hook_module(HookModule {
        id: "filter",
        wasm: answering(&json!({ "action": "allow" })),
        hooks: vec![
            interceptor("message.pre_send", "reject", &["content"]),
            interceptor("message.pre_edit", "reject", &["content"]),
        ],
    })
    .await;
}

async fn admin(w: &World) -> UserId {
    let boss = w.store.create_user("boss", "Boss").await.unwrap().id;
    let role = w
        .store
        .create_role("admin", Permissions::ADMINISTRATOR, false)
        .await
        .unwrap();
    w.store.assign_role(boss, role).await.unwrap();
    boss
}

/// Installs a module whose command posts one message to `channel`.
async fn install_poster(w: &World, channel: ChannelId) {
    let post = post_request(&channel.to_string(), "from a module");
    w.install(Install {
        id: "poster",
        wasm: host_call_loop_wasm(&post, 1),
        declared: &["message.post"],
        approved_host: &["message.post"],
    })
    .await;
}

/// Makes `request` with `held` threads taken, so its hooks wait, and `change` happen meanwhile.
async fn meanwhile<T>(
    held: usize,
    request: impl Future<Output = T>,
    change: impl Future<Output = ()>,
) -> T {
    let threads = hold_threads(held).await;
    let change = async {
        tokio::time::sleep(Duration::from_millis(250)).await;
        change.await;
        drop(threads);
    };
    tokio::join!(request, change).0
}

#[test]
fn a_timeout_while_the_hooks_run_stops_every_kind_of_write() {
    starvable_runtime(THREADS).block_on(async {
        let w = world("slimm-recheck-timeout").await;
        let channel = general(&w).await;
        let boss = admin(&w).await;
        install_surface_app(&w).await;
        install_poster(&w, channel).await;
        let hook = webhook(&w, channel).await;
        let hook_user = w.store.list_webhooks().await.unwrap()[0].principal_id;
        let (helper, helper_token) = bot(&w).await;
        allow_everything(&w).await;

        let uri = format!("/channels/{channel}/messages");
        let (_, mine) = w.say(channel, "mine").await;
        let mine = mine["id"].as_str().unwrap();
        let theirs = json!({
            "id": MessageId::generate().to_string(),
            "content": "pick one",
            "components": buttons("Go"),
        });
        let (_, theirs) = w.call_json_as(&helper_token, ("POST", &uri), theirs).await;
        let press = format!("{uri}/{}/components", theirs["id"].as_str().unwrap());
        w.run_in("poster", Some(channel)).await;
        let before = w.list_messages_json(channel).await;
        assert_eq!(before.len(), 3, "{before:?}");

        let everyone = [w.user.id, hook_user, helper];
        let time_out = || async {
            for who in everyone {
                w.store
                    .set_member_timeout(who, IN_2100, None, boss)
                    .await
                    .unwrap();
            }
        };
        let forgive = || async {
            for who in everyone {
                w.store.clear_member_timeout(who, boss).await.unwrap();
            }
        };
        let mut answers = Vec::new();
        for path in ["send", "edit", "poll", "app", "webhook", "buttons"] {
            let request = async {
                match path {
                    "send" => w.say(channel, "late").await,
                    "edit" => w.edit(channel, mine, "late").await,
                    "poll" => create_poll(&w, channel, poll("", "late?", &["yes", "no"])).await,
                    "app" => launch(&w, channel, "late").await,
                    "webhook" => {
                        w.call_json("POST", &hook, json!({ "content": "late" }))
                            .await
                    }
                    _ => {
                        let change = json!({ "components": buttons("Late") });
                        w.call_json_as(&helper_token, ("PUT", &press), change).await
                    }
                }
            };
            let (status, _) = meanwhile(THREADS, request, time_out()).await;
            answers.push((path, status));
            forgive().await;
        }
        let refused = ["send", "edit", "poll", "app", "webhook", "buttons"].map(|p| (p, 403));
        assert_eq!(answers, refused);

        let run = w.run_in("poster", Some(channel));
        let answer = meanwhile(THREADS - 1, run, time_out()).await;
        assert!(answer.to_string().contains("not permitted"), "{answer}");
        forgive().await;
        assert_eq!(w.list_messages_json(channel).await, before);
    });
}

#[test]
fn somebody_removed_while_the_hooks_run_gets_nothing_stored() {
    starvable_runtime(THREADS).block_on(async {
        let w = world("slimm-recheck-removed").await;
        let channel = general(&w).await;
        let boss = admin(&w).await;
        allow_everything(&w).await;
        assert_eq!(w.say(channel, "hello").await.0, 200);
        let remove = async {
            w.store
                .remove_from_space(w.user.id, boss, None)
                .await
                .unwrap();
        };
        let (status, body) = meanwhile(THREADS, w.say(channel, "late"), remove).await;
        assert_eq!(status, 403, "{body}");
        let stored = w.store.list_messages(channel, None, 10).await.unwrap();
        assert_eq!(stored.len(), 1, "{stored:?}");
    });
}

#[test]
fn a_modules_post_is_dropped_once_its_run_is_over() {
    starvable_runtime(THREADS).block_on(async {
        let w = world("slimm-recheck-deadline").await;
        let channel = general(&w).await;
        install_poster(&w, channel).await;
        allow_everything(&w).await;
        w.run_in("poster", Some(channel)).await;
        assert_eq!(w.list_messages_json(channel).await.len(), 1);

        let threads = hold_threads(THREADS - 1).await;
        let answer = w.run_in("poster", Some(channel)).await;
        assert!(!answer.to_string().contains("message_id"), "{answer}");
        drop(threads);
        // Long enough for a hook that now has its thread to answer and the post to be stored.
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(w.list_messages_json(channel).await.len(), 1);
    });
}
