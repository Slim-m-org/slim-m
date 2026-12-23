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
    (
        "create_thread",
        "no tags; a private one needs Manage Channels and Manage Roles",
    ),
    (
        "update_guild",
        "name, description, icon, banner, welcome channel, quiet room",
    ),
    ("create_channel_invite", "no temporary members, no target"),
    ("list_guild_invites", "needs Create Invite and Manage Roles"),
    (
        "list_channel_invites",
        "needs Create Invite and Manage Roles",
    ),
    (
        "update_voice_channel_status",
        "is the channel's topic, needs Manage Channels",
    ),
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

/// What slim-m will not have, and why. Where no answer is named and the address is not served, a
/// bot gets the one for an unknown address: 404 with code 0.
const NOT_PLANNED: &[(&str, &[&str])] = &[
    (
        "no shop",
        &[
            "get_entitlements",
            "create_entitlement",
            "get_entitlement",
            "delete_entitlement",
            "consume_entitlement",
            "get_sku_subscriptions",
            "get_sku_subscription",
        ],
    ),
    (
        "no Discord activities",
        &["applications_get_activity_instance"],
    ),
    (
        "no linked roles",
        &[
            "get_application_role_connections_metadata",
            "update_application_role_connections_metadata",
        ],
    ),
    (
        "no announcement channels (50024)",
        &["follow_channel", "crosspost_message"],
    ),
    (
        "no stages (50024, or 10067 for one that runs)",
        &[
            "create_stage_instance",
            "get_stage_instance",
            "update_stage_instance",
            "delete_stage_instance",
        ],
    ),
    (
        "bots are in no group conversations",
        &["add_group_dm_user", "delete_group_dm_user"],
    ),
    (
        "no server templates; the list is empty",
        &[
            "get_guild_template",
            "list_guild_templates",
            "create_guild_template",
            "sync_guild_template",
            "update_guild_template",
            "delete_guild_template",
        ],
    ),
    (
        "no onboarding; it reads as switched off",
        &[
            "get_guilds_onboarding",
            "put_guilds_onboarding",
            "get_guild_new_member_welcome",
        ],
    ),
    (
        "no welcome screen (10069)",
        &["get_guild_welcome_screen", "update_guild_welcome_screen"],
    ),
    (
        "no widget; it reads as switched off (50004)",
        &[
            "get_guild_widget_settings",
            "update_guild_widget_settings",
            "get_guild_widget",
            "get_guild_widget_png",
        ],
    ),
    (
        "no vanity address; it reads as none",
        &["get_guild_vanity_url"],
    ),
    (
        "joins are paused by people, not for a time",
        &["update_guild_incident_actions"],
    ),
    (
        "who waits to be let in is for people to decide",
        &["get_guild_join_requests", "action_guild_join_request"],
    ),
    (
        "an invite is for whoever has its code",
        &[
            "get_invite_target_users",
            "update_invite_target_users",
            "bulk_add_invite_target_users",
            "bulk_remove_invite_target_users",
            "get_invite_target_users_job_status",
            "add_invite_target_user",
            "remove_invite_target_user",
        ],
    ),
    (
        "Discord's own service for games",
        &[
            "create_or_join_lobby",
            "create_lobby",
            "get_lobby",
            "edit_lobby",
            "delete_lobby",
            "edit_lobby_channel_link",
            "leave_lobby",
            "create_linked_lobby_guild_invite_for_self",
            "bulk_update_lobby_members",
            "add_lobby_member",
            "delete_lobby_member",
            "create_linked_lobby_guild_invite_for_user",
            "get_lobby_messages",
            "create_lobby_message",
            "update_lobby_message_external_moderation_metadata",
            "update_user_message_external_moderation_metadata",
            "partner_sdk_unmerge_provisional_account",
            "bot_partner_sdk_unmerge_provisional_account",
            "partner_sdk_token",
            "bot_partner_sdk_token",
        ],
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
    let known = |id: &&&str| description().operations.iter().any(|one| one.id == **id);
    let never = NOT_PLANNED.iter().flat_map(|(_, ids)| ids.iter());
    assert_eq!(
        never.clone().filter(known).count(),
        never.count(),
        "a name nobody has"
    );
    let mut lines = vec![
        "| Operation | Address | State |".to_owned(),
        "| --- | --- | --- |".to_owned(),
    ];
    let mut counts = [0_usize; 4];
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
        let mut never = NOT_PLANNED.iter();
        let never = never.find(|(_, ids)| ids.contains(&operation.id.as_str()));
        let (at, state) = match (is_missing(reply.status, &reply.body), partly) {
            (_, None) if never.is_some() => (3, format!("not planned: {}", never.unwrap().0)),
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
        "{} done, {} partly, {} missing, {} not planned.",
        counts[0], counts[1], counts[2], counts[3]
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
