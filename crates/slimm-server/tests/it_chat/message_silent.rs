// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `silent` on `POST /channels/{id}/messages`: a bot's message that arrives and counts as unread
//! but mentions nobody, not those in its thread either, and not after an edit.

use axum::http::StatusCode;
use serde_json::{Value, json};
use uuid::Uuid;

use super::message_agent_names::{World, found, id_of, world};
use crate::support;
use support::app::{call, state};
use support::ws::{connect, read_frame_of_type, serve};

impl World {
    /// Whether `message` mentions the admin, who started the thread.
    async fn mentions_admin(&self, channel: &str, message: &Value) -> bool {
        let path = format!("/channels/{channel}/messages");
        let page = self.ok(&self.app.admin.token, "GET", &path, None).await;
        found(&page, id_of(message))["mentions_me"] == true
    }

    async fn edit(&self, message: &Value, content: &str) {
        let path = format!("/channels/{}/messages/{}", self.thread, id_of(message));
        let body = Some(json!({"content": content}));
        self.ok(&self.bot, "PATCH", &path, body).await;
    }

    async fn unread_in_thread(&self) -> Value {
        let path = format!("/channels/{}/messages", self.general);
        let page = self.ok(&self.app.admin.token, "GET", &path, None).await;
        page[0]["thread_unread_count"].clone()
    }
}

#[tokio::test]
async fn a_silent_post_is_unread_and_mentions_nobody_in_its_thread() {
    let w = world("silent-thread").await;
    let loud = w.send(&w.bot, &w.thread, json!({})).await;
    assert!(w.mentions_admin(&w.thread, &loud).await);
    assert!(loud["silent"].is_null());

    let named = json!({"silent": true, "content": "done, @admin"});
    let silent = w.send(&w.bot, &w.thread, named).await;
    assert_eq!(silent["silent"], true);
    assert!(!w.mentions_admin(&w.thread, &silent).await);
    assert_eq!(w.unread_in_thread().await, 2);
}

#[tokio::test]
async fn a_silent_reply_pings_nobody() {
    let w = world("silent-reply").await;
    let asked = w.send(&w.app.admin.token, &w.general, json!({})).await;
    for silent in [false, true] {
        let body = json!({"silent": silent, "reply_to_id": id_of(&asked), "mention_reply": true});
        let reply = w.send(&w.bot, &w.general, body).await;
        assert_eq!(w.mentions_admin(&w.general, &reply).await, !silent);
    }
}

#[tokio::test]
async fn an_edit_brings_no_mention_back() {
    let w = world("silent-edit").await;
    let body = json!({"silent": true, "content": "one @admin"});
    let silent = w.send(&w.bot, &w.thread, body).await;
    let loud = w.send(&w.bot, &w.thread, json!({})).await;
    for text in ["two @admin", "three"] {
        w.edit(&silent, text).await;
        w.edit(&loud, text).await;
        assert!(!w.mentions_admin(&w.thread, &silent).await, "{text}");
        assert!(w.mentions_admin(&w.thread, &loud).await, "{text}");
    }
    // Whom an edit names for the first time is mentioned, as in any other message.
    w.edit(&silent, "four @admin").await;
    assert!(w.mentions_admin(&w.thread, &silent).await);
}

#[tokio::test]
async fn only_a_bot_may_post_silently() {
    let w = world("silent-people").await;
    for (silent, status) in [(true, StatusCode::BAD_REQUEST), (false, StatusCode::OK)] {
        let body = json!({"silent": silent});
        let sent = w.try_send(&w.app.member.token, &w.general, body).await;
        assert_eq!(sent.0, status, "{}", sent.1);
    }
}

#[tokio::test]
async fn the_live_frame_says_that_a_post_was_silent() {
    let w = world("silent-live").await;
    let state = state(w.app.store.clone());
    let ctx = w.app.store.authenticate(&w.app.admin.token).await;
    let ctx = ctx.unwrap().unwrap();
    let (ticket, _) = w.app.store.mint_ws_ticket(&ctx).await.unwrap();
    let mut ws = connect(serve(state.clone()).await, &ticket).await;
    let router = slimm_server::http::router(state);

    let path = format!("/channels/{}/messages", w.thread);
    for silent in [true, false] {
        let body = json!({"id": Uuid::now_v7(), "content": "done", "silent": silent});
        let sent = call(&router, "POST", &path, Some(&w.bot), Some(body)).await;
        assert_eq!(sent.0, StatusCode::OK);
        let frame = read_frame_of_type(&mut ws, "message.created").await;
        assert_eq!(frame["message"]["mentions_me"], !silent);
        // Left out, not false, when it was an ordinary one.
        assert_eq!(
            frame["message"].get("silent"),
            silent.then_some(&json!(true))
        );
    }

    let made = w.app.store.create_webhook(
        slimm_server::ids::ChannelId(w.general.parse().unwrap()),
        "alerts",
        w.app.admin.id,
    );
    let made = made.await.unwrap();
    let path = format!("/webhooks/{}/{}", made.webhook.id, made.token);
    for (allowed, silent) in [(json!({"parse": []}), true), (Value::Null, false)] {
        let body = json!({"content": "paging", "allowed_mentions": allowed});
        let sent = call(&router, "POST", &path, None, Some(body)).await;
        assert_eq!(sent.0, StatusCode::NO_CONTENT);
        let frame = read_frame_of_type(&mut ws, "message.created").await;
        assert_eq!(frame["message"].get("silent").is_some(), silent);
    }
}
