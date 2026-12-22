// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which of the operations Discord describes for bots are served, as a table.

use axum::http::StatusCode;
use serde_json::Value;

use super::description::description;
use super::world::World;

/// Served, but not everything Discord's own does.
const PARTLY: &[(&str, &str)] = &[
    ("create_message", "no polls or stickers"),
    ("update_message", "files stay as they were sent"),
    (
        "update_original_webhook_message",
        "files stay as they were sent",
    ),
    ("update_webhook_message", "files stay as they were sent"),
    ("update_my_user", "no banner"),
    ("update_my_guild_member", "the name, not the pictures"),
    ("update_guild_member", "no flags"),
    ("update_voice_state", "no stages, so always refused"),
    ("update_self_voice_state", "no stages, so always refused"),
    ("prune_guild", "needs Manage Server beside Kick Members"),
    (
        "preview_prune_guild",
        "needs Manage Server beside Kick Members",
    ),
    (
        "create_guild_channel",
        "text, voice, category and forum, no bitrate or tags",
    ),
    ("update_channel", "no bitrate, region or tags"),
    ("create_thread", "no tags; private ones are channels"),
    ("create_guild_role", "ten colours, no icon"),
    ("update_guild_role", "ten colours, no icon"),
    ("list_guild_application_command_permissions", "always empty"),
    (
        "get_guild_application_command_permissions",
        "always unknown",
    ),
    ("execute_webhook", "for the token of an interaction"),
    ("get_webhook_message", "for the token of an interaction"),
    (
        "get_original_webhook_message",
        "for the token of an interaction",
    ),
    ("delete_webhook_message", "for the token of an interaction"),
    (
        "delete_original_webhook_message",
        "for the token of an interaction",
    ),
];

/// An address no route knows answers with code 0 and this.
fn is_missing(status: StatusCode, body: &Value) -> bool {
    status == StatusCode::METHOD_NOT_ALLOWED
        || (status == StatusCode::NOT_FOUND && body["message"] == "404: Not Found")
}

/// Run with `--no-capture` to read the table; docs/discord-compat/operations.md is this output.
#[tokio::test]
async fn the_table_of_operations_is_up_to_date() {
    let world = World::start("coverage").await;
    let mut lines = vec![
        "| Operation | Address | State |".to_owned(),
        "| --- | --- | --- |".to_owned(),
    ];
    let mut counts = [0_usize; 3];
    for operation in &description().operations {
        let address: Vec<&str> = operation
            .path
            .split('/')
            .map(|part| if part.starts_with('{') { "1" } else { part })
            .collect();
        let request = axum::http::Request::builder()
            .method(operation.method.as_str())
            .uri(format!("/api/v10{}", address.join("/")))
            .header("authorization", "Bot nobody");
        let reply = world
            .raw(request.body(axum::body::Body::empty()).unwrap())
            .await;
        let partly = PARTLY.iter().find(|(id, _)| *id == operation.id);
        let (at, state) = match (is_missing(reply.status, &reply.body), partly) {
            (true, None) => (2, "missing".to_owned()),
            (true, Some(_)) => panic!("{} is listed as partly served", operation.id),
            (false, Some((_, why))) => (1, format!("partly: {why}")),
            (false, None) => (0, "done".to_owned()),
        };
        counts[at] += 1;
        lines.push(format!(
            "| {} | `{} {}` | {state} |",
            operation.id, operation.method, operation.path
        ));
    }
    let head = format!(
        "{} done, {} partly, {} missing.",
        counts[0], counts[1], counts[2]
    );
    println!("{head}\n\n{}", lines.join("\n"));
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../docs/discord-compat/operations.md"
    );
    let written = std::fs::read_to_string(path).unwrap_or_default();
    assert!(
        written.contains(&head) && lines.iter().all(|line| written.contains(line)),
        "{path} is out of date; its new text is above"
    );
}
