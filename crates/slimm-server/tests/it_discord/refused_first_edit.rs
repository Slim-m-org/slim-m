// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot that asked for time and whose first try at the answer is refused, then says so.

use serde_json::{Value, json};

use super::interactions::{Stage, stage};

/// A command the bot answers with "I need time": the stage and where the answer goes.
async fn deferred(name: &str) -> (Stage, String) {
    let mut stage = stage(name, json!({"name": "slow", "description": "x"})).await;
    let sent = stage.run(json!([]), None).await;
    let reply = stage.answer(&sent, json!({"type": 5})).await;
    assert_eq!(reply.status, 200, "{}", reply.body);
    let hook = stage.webhook(&sent);
    (stage, hook)
}

fn too_long() -> Value {
    json!({"content": "x".repeat(2001)})
}

fn sorry() -> Value {
    json!({"content": "Something went wrong"})
}

#[tokio::test]
async fn a_refused_first_edit_leaves_the_answer_to_be_given() {
    let (stage, hook) = deferred("refused-edit").await;
    let original = format!("{hook}/messages/@original");
    let refused = stage.world.call("PATCH", &original, too_long()).await;
    assert_eq!(refused.status, 400, "{}", refused.body);

    let second = stage.world.call("PATCH", &original, sorry()).await;
    assert_eq!(
        (second.status.as_u16(), &second.body["content"]),
        (200, &json!("Something went wrong")),
        "{}",
        second.body
    );
}

#[tokio::test]
async fn a_refused_first_followup_leaves_the_answer_to_be_given() {
    let (stage, hook) = deferred("refused-followup").await;
    let refused = stage.world.call("POST", &hook, too_long()).await;
    assert_eq!(refused.status, 400, "{}", refused.body);

    let second = stage.world.call("POST", &hook, sorry()).await;
    assert_eq!(
        (second.status.as_u16(), &second.body["content"]),
        (200, &json!("Something went wrong")),
        "{}",
        second.body
    );
}
