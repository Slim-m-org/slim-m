// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Each way of showing words or files, or reaching somebody.

use axum::http::StatusCode;
use serde_json::json;
use uuid::Uuid;

use super::{LINK, Limited, passed, refused};
use crate::support;
use support::app::register_account;

#[tokio::test]
async fn plain_words_pass_and_links_and_mass_mentions_do_not() {
    let t = Limited::start().await;
    let token = &t.app.member.token;
    passed(t.say(token, "hello there @admin").await);
    for content in [
        LINK,
        "HTTPS://EXAMPLE.COM",
        "[x](http://a.b)",
        "@everyone",
        "hi @here",
    ] {
        refused(t.say(token, content).await);
    }
    let (_, body) = t.say(token, LINK).await;
    assert_eq!(
        body["error"],
        "new accounts can't post links yet, you can in 24 hours"
    );
    assert!(body["retry_after_seconds"].as_i64().unwrap() > 86_000);
}

#[tokio::test]
async fn a_send_that_already_landed_is_not_refused_on_its_retry() {
    let t = Limited::start().await;
    t.set_limit(0).await;
    let body = json!({ "id": Uuid::now_v7(), "content": LINK });
    passed(t.member("POST", &t.messages(), Some(body.clone())).await);
    t.set_limit(86_400).await;
    passed(t.member("POST", &t.messages(), Some(body)).await);
}

#[tokio::test]
async fn an_edit_cannot_put_a_link_in_afterwards() {
    let t = Limited::start().await;
    let (_, sent) = t.say(&t.app.member.token, "plain").await;
    let uri = format!("{}/{}", t.messages(), sent["id"].as_str().unwrap());
    passed(
        t.member("PATCH", &uri, Some(json!({ "content": "still plain" })))
            .await,
    );
    for content in [LINK, "@everyone"] {
        refused(
            t.member("PATCH", &uri, Some(json!({ "content": content })))
                .await,
        );
    }
}

#[tokio::test]
async fn a_forward_cannot_carry_somebody_elses_link() {
    let t = Limited::start().await;
    let (_, linked) = t.say(&t.app.admin.token, LINK).await;
    let (_, plain) = t.say(&t.app.admin.token, "words").await;
    let forward = |from: &serde_json::Value| json!({ "id": Uuid::now_v7(), "content": "", "forwarded_from_id": from["id"] });
    refused(
        t.member("POST", &t.messages(), Some(forward(&linked)))
            .await,
    );
    passed(t.member("POST", &t.messages(), Some(forward(&plain))).await);
}

#[tokio::test]
async fn polls_are_held_like_messages() {
    let t = Limited::start().await;
    let uri = format!("{}/polls", t.messages());
    let poll = |question: &str, option: &str| json!({ "id": Uuid::now_v7(), "content": "", "question": question, "options": [option, "no"] });
    refused(t.member("POST", &uri, Some(poll(LINK, "yes"))).await);
    refused(t.member("POST", &uri, Some(poll("well?", LINK))).await);
    passed(t.member("POST", &uri, Some(poll("well?", "yes"))).await);
}

#[tokio::test]
async fn the_profile_takes_words_and_no_links() {
    let t = Limited::start().await;
    for field in ["display_name", "status_text", "about", "pronouns"] {
        let body = json!({ field: "http://a.io" });
        refused(t.member("PATCH", "/me", Some(body)).await);
    }
    passed(
        t.member("PATCH", "/me", Some(json!({ "about": "@everyone hi" })))
            .await,
    );
    let nickname = json!({ "nickname": "http://a.io" });
    refused(t.member("PUT", "/me/nickname", Some(nickname)).await);
}

#[tokio::test]
async fn nothing_can_be_uploaded() {
    let t = Limited::start().await;
    let token = &t.app.member.token;
    let channel = format!("/attachments?filename=a.png&channel_id={}", t.general);
    for uri in [
        "/attachments?filename=a.png",
        &channel,
        "/me/avatar",
        "/me/banner",
        "/me/call-tile-picture",
    ] {
        refused(t.raw(uri, token).await);
    }
    let session = json!({ "size": 10, "filename": "a.txt" });
    refused(
        t.member("POST", "/attachments/uploads", Some(session))
            .await,
    );
    passed(t.raw("/me/avatar", &t.app.admin.token).await);
}

#[tokio::test]
async fn a_file_somebody_else_uploaded_cannot_be_reused() {
    let t = Limited::start().await;
    let (status, file) = t
        .raw("/attachments?filename=a.png", &t.app.admin.token)
        .await;
    assert_eq!(status, StatusCode::CREATED, "{file}");
    let shown = json!({ "id": Uuid::now_v7(), "content": "", "attachment_ids": [file["id"]] });
    passed(t.admin("POST", &t.messages(), Some(shown.clone())).await);
    let again = json!({ "id": Uuid::now_v7(), "content": "", "attachment_ids": [file["id"]] });
    refused(t.member("POST", &t.messages(), Some(again)).await);
}

#[tokio::test]
async fn a_stranger_cannot_be_messaged_but_a_moderator_and_a_writer_can() {
    let t = Limited::start().await;
    let stranger = register_account(&t.app.store, "stranger").await;
    let other = register_account(&t.app.store, "other").await;
    let open = |id| format!("/dms/{id}");

    let (status, why) = t.member("POST", &open(stranger.id), None).await;
    assert_eq!(
        why["error"],
        "New accounts can't start private messages yet. They can write to you first, \
         or you can write to a moderator."
    );
    refused((status, why));
    passed(t.member("POST", &open(t.app.admin.id), None).await);
    passed(t.member("POST", &open(t.app.member.id), None).await);

    let group = json!({ "user_ids": [stranger.id.to_string(), t.app.admin.id.to_string()] });
    refused(t.member("POST", "/dms/groups", Some(group)).await);

    // The stranger is as new as the member, and only an old hand may write first.
    t.age(stranger.id, 86_401).await;
    let theirs = open(t.app.member.id);
    passed(t.app.call("POST", &theirs, &stranger.token, None).await);
    passed(t.member("POST", &open(stranger.id), None).await);

    let group = json!({ "user_ids": [stranger.id.to_string(), t.app.admin.id.to_string()], "name": "three" });
    let (status, made) = t.member("POST", "/dms/groups", Some(group)).await;
    assert!(status.is_success(), "{made}");
    let add = format!(
        "/dms/groups/{}/members",
        made["channel_id"].as_str().unwrap()
    );
    refused(
        t.member(
            "POST",
            &add,
            Some(json!({ "user_id": other.id.to_string() })),
        )
        .await,
    );
}

#[tokio::test]
async fn a_stranger_cannot_be_drawn_into_a_private_thread() {
    let t = Limited::start().await;
    let stranger = register_account(&t.app.store, "stranger").await;
    let thread = Uuid::now_v7();
    let uri = format!("/channels/{}/private-threads", t.general);
    let body = json!({ "id": thread, "name": "quiet" });
    passed(t.admin("POST", &uri, Some(body)).await);
    let add = |id| format!("/channels/{thread}/thread-members/{id}");
    // Let in by someone who may, so the limited member is in the thread at all.
    passed(t.admin("PUT", &add(t.app.member.id), None).await);
    refused(t.member("PUT", &add(stranger.id), None).await);
    passed(t.member("PUT", &add(t.app.admin.id), None).await);
}

#[tokio::test]
async fn a_name_with_a_link_cannot_be_registered_where_new_accounts_are_limited() {
    let t = Limited::start().await;
    let open = json!({ "join_policy": "open" });
    passed(t.admin("PATCH", "/space/settings", Some(open)).await);
    let body = json!({
        "username": "fresh", "display_name": "http://a.io",
        "password": "hunter2hunter2", "device_name": "cli"
    });
    refused(support::app::call(&t.app.router, "POST", "/auth/register", None, Some(body)).await);
}
