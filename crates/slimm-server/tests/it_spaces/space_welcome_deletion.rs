// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deleting an account takes its name out of its own welcome post, and out of nothing anybody wrote.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub, MessageEvent};
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::store::{Edited, ReportSubject};

use super::space_welcome::{join, messages};
use crate::support;
use support::app::call_as as call;
use support::overwrite_harness::{general_channel_id, new_store, register};
use support::reports::StoreReportExt;

/// The template names both placeholders, and a literal mention that only starts like the joiner's.
const TEMPLATE: &str = "{user} joined. Ask @sam.lee about {user}.";

fn contents(listed: &[Value]) -> Vec<&str> {
    listed
        .iter()
        .map(|m| m["content"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn deleting_the_joiner_renames_them_in_their_welcome_post_and_its_copies() {
    let (store, _guard) = new_store("slimm-welcome-deletion").await;
    let (root, root_id) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let hub = Hub::new();
    let router = support::app::builder(store.clone())
        .hub(hub.clone())
        .router();
    let elsewhere = store.create_channel("elsewhere", "text").await.unwrap();
    let elsewhere = elsewhere.id.0.to_string();
    let (status, body) = call(
        &router,
        "PATCH",
        "/space/settings",
        &root,
        Some(json!({
            "welcome_enabled": true,
            "welcome_channel_id": general,
            "welcome_message": TEMPLATE,
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let (_, sam_token) = join(&router, &store, &root, "sam").await;
    join(&router, &store, &root, "pat").await;
    let (_, me) = call(&router, "GET", "/me", &sam_token, None).await;
    let sam = me["id"].as_str().unwrap().to_owned();
    let posted = messages(&router, &root, &general).await;
    let welcome = posted
        .iter()
        .find(|m| m["content"].as_str().unwrap().starts_with("@sam "))
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let welcome_id = MessageId(welcome.parse().unwrap());
    let author = store.welcome_author().await.unwrap();
    // Nothing edits a welcome post today; an earlier version holding the name is made to cover the history.
    let edited = store
        .edit_message(welcome_id, "@sam joined. Hello @sam.", author)
        .await
        .unwrap();
    assert!(matches!(edited, Edited::Edited { .. }));

    let (status, body) = call(
        &router,
        "POST",
        &format!("/channels/{general}/messages"),
        &root,
        Some(json!({ "id": MessageId::generate().0.to_string(), "content": "welcome @sam" })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (status, forward) = call(
        &router,
        "POST",
        &format!("/channels/{elsewhere}/messages"),
        &root,
        Some(json!({
            "id": MessageId::generate().0.to_string(),
            "content": "look, @sam",
            "forwarded_from_id": welcome,
        })),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{forward}");
    let reporter = root_id.parse().unwrap();
    store
        .file_report(
            slimm_server::ids::UserId(reporter),
            ReportSubject::Message(welcome_id),
            "why is @sam here",
        )
        .await
        .unwrap();

    let general_id = ChannelId(general.parse().unwrap());
    let ops_before = store
        .message_ops_since(general_id, 0, 100)
        .await
        .unwrap()
        .ops
        .len();
    let mut rx = hub.subscribe();

    let (status, body) = call(
        &router,
        "DELETE",
        &format!("/members/{sam}/account"),
        &root,
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");

    let after = messages(&router, &root, &general).await;
    let mut listed = contents(&after);
    listed.sort_unstable();
    let mut expected = vec!["Deleted user joined. Hello Deleted user.", "welcome @sam"];
    let untouched = posted
        .iter()
        .map(|m| m["content"].as_str().unwrap())
        .find(|c| c.starts_with("@pat "))
        .unwrap();
    expected.push(untouched);
    expected.sort_unstable();
    assert_eq!(listed, expected);

    let (_, history) = call(
        &router,
        "GET",
        &format!("/channels/{general}/messages/{welcome}/history"),
        &root,
        None,
    )
    .await;
    let history = history.to_string();
    assert!(
        history.contains("Deleted user joined. Ask @sam.lee about Deleted user."),
        "{history}"
    );
    assert!(!history.contains("@sam "), "{history}");

    let (_, copies) = call(
        &router,
        "GET",
        &format!("/channels/{elsewhere}/messages"),
        &root,
        None,
    )
    .await;
    assert_eq!(copies[0]["content"], "look, @sam");
    assert_eq!(
        copies[0]["forwarded"]["content"],
        "Deleted user joined. Hello Deleted user."
    );

    let reports = store.list_open_reports(None, &[], 50).await.unwrap();
    assert_eq!(
        reports[0].snapshot.as_deref(),
        Some("Deleted user joined. Hello Deleted user.")
    );
    assert_eq!(reports[0].reason, "why is @sam here");

    let (status, found) = call(&router, "GET", "/search/messages?q=deleted", &root, None).await;
    assert_eq!(status, StatusCode::OK, "{found}");
    assert!(found.to_string().contains(&welcome), "{found}");

    let ops = store
        .message_ops_since(general_id, 0, 100)
        .await
        .unwrap()
        .ops;
    assert_eq!(ops.len(), ops_before + 1, "one edit for the welcome post");
    assert_eq!(ops.last().unwrap().message_id, welcome_id);

    let copy_id = MessageId(forward["id"].as_str().unwrap().parse().unwrap());
    let elsewhere_id = ChannelId(elsewhere.parse().unwrap());
    let copy_ops = store.message_ops_since(elsewhere_id, 0, 100).await.unwrap();
    assert_eq!(
        copy_ops
            .ops
            .iter()
            .map(|op| op.message_id)
            .collect::<Vec<_>>(),
        [copy_id],
        "one edit for the forwarded copy"
    );

    let mut announced = Vec::new();
    while let Ok(event) = rx.try_recv() {
        let event = match event {
            Event::Stamped { event, .. } => *event,
            other => other,
        };
        if let Event::Message(MessageEvent::Edited { message, .. }) = event {
            announced.push((message.id, message.content.clone()));
        }
    }
    assert!(
        announced
            .iter()
            .any(|(id, content)| *id == welcome_id && !content.contains("@sam")),
        "{announced:?}"
    );
    assert_eq!(announced.len(), 2, "the post and its copy: {announced:?}");
}

/// Review: a report about a forward of the welcome post loses the name like the forward does.
#[tokio::test]
async fn a_report_about_a_forwarded_welcome_loses_the_name() {
    let (store, _guard) = new_store("slimm-welcome-report").await;
    let (root, root_id) = register(&store, "root").await;
    let general = general_channel_id(&store).await;
    let router = support::app::builder(store.clone()).router();
    let settings = json!({"welcome_enabled": true, "welcome_channel_id": general, "welcome_message": TEMPLATE});
    let (status, body) = call(&router, "PATCH", "/space/settings", &root, Some(settings)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (_, sam_token) = join(&router, &store, &root, "sam").await;
    let (_, me) = call(&router, "GET", "/me", &sam_token, None).await;
    let sam = me["id"].as_str().unwrap();
    let posted = messages(&router, &root, &general).await;
    let welcome = posted
        .iter()
        .find(|m| m["content"].as_str().unwrap().starts_with("@sam "))
        .unwrap()["id"]
        .clone();
    let forward = json!({"id": MessageId::generate().0.to_string(), "content": "", "forwarded_from_id": welcome});
    let path = format!("/channels/{general}/messages");
    let (status, forward) = call(&router, "POST", &path, &root, Some(forward)).await;
    assert_eq!(status, StatusCode::OK, "{forward}");
    store
        .file_report(
            slimm_server::ids::UserId(root_id.parse().unwrap()),
            ReportSubject::Message(MessageId(forward["id"].as_str().unwrap().parse().unwrap())),
            "why",
        )
        .await
        .unwrap();
    let path = format!("/members/{sam}/account");
    let (status, body) = call(&router, "DELETE", &path, &root, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    let reports = store.list_open_reports(None, &[], 50).await.unwrap();
    let copy = reports[0].snapshot.clone().unwrap();
    assert!(!copy.contains("@sam "), "{copy}");
}
