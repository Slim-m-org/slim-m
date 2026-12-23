// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which of the operations Discord describes for bots are served, as a table.

use axum::http::StatusCode;
use serde_json::Value;

use super::description::{Operation, description};
use super::world::{PLAIN, World, make_bot};

/// Served, but not everything Discord's own does.
const PARTLY: &[(&str, &str)] = &[
    (
        "update_my_application",
        "the description, shown as what the bot says about itself",
    ),
    (
        "update_application",
        "the bot's own, and its description only",
    ),
    (
        "create_message",
        "no stickers; polls of 2 to 4 answers and one vote each",
    ),
    ("update_my_guild_member", "the name, not the pictures"),
    (
        "update_guild_member",
        "no flags; only the owner changes the owner's own roles, so a role menu gives them none",
    ),
    (
        "add_guild_member_role",
        "not to the owner, whose roles only they change",
    ),
    (
        "delete_guild_member_role",
        "not from the owner, whose roles only they change",
    ),
    (
        "list_guild_audit_log_entries",
        "changes to the server need Manage Server too, and say what changed but not from what",
    ),
    (
        "leave_guild",
        "the bot's token ends with it; the owner gives it a new one",
    ),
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
    ("create_guild_emoji", "for everybody, not for roles"),
    ("update_guild_emoji", "the name, not the roles"),
    ("list_application_emojis", "the server's that the bot added"),
    (
        "create_application_emoji",
        "a server emoji, so it needs Manage Server",
    ),
    ("create_guild_soundboard_sound", "mp3 and wav, no volume"),
    ("update_guild_soundboard_sound", "no volume"),
    ("send_soundboard_sound", "only a bot in the call"),
    ("get_answer_voters", "always refused, votes are secret"),
    ("create_webhook", "no picture"),
    ("update_webhook", "the name, not the picture or the channel"),
    ("update_webhook_by_token", "the name, not the picture"),
    ("execute_webhook", "no picture for one message"),
];

/// What slim-m is not going to have, and why. The start of an id stands for all with it.
const NEVER: &[(&str, &str)] = &[
    ("get_entitlement", "no shop"),
    ("create_entitlement", "no shop"),
    ("delete_entitlement", "no shop"),
    ("consume_entitlement", "no shop"),
    ("get_sku_subscription", "no shop"),
    ("applications_get_activity_instance", "web apps instead"),
    ("upload_application_attachment", "web apps instead"),
    (
        "get_application_role_connections",
        "roles do not hang on Discord accounts",
    ),
    (
        "update_application_role_connections",
        "roles do not hang on Discord accounts",
    ),
    (
        "add_group_dm_user",
        "group conversations are their members'",
    ),
    (
        "delete_group_dm_user",
        "group conversations are their members'",
    ),
    ("get_guild_template", "one deployment is one server"),
    ("list_guild_templates", "one deployment is one server"),
    ("create_guild_template", "one deployment is one server"),
    ("sync_guild_template", "one deployment is one server"),
    ("update_guild_template", "one deployment is one server"),
    ("delete_guild_template", "one deployment is one server"),
    (
        "list_auto_moderation_rules",
        "nothing scans messages by itself",
    ),
    (
        "create_auto_moderation_rule",
        "nothing scans messages by itself",
    ),
    (
        "get_auto_moderation_rule",
        "nothing scans messages by itself",
    ),
    (
        "update_auto_moderation_rule",
        "nothing scans messages by itself",
    ),
    (
        "delete_auto_moderation_rule",
        "nothing scans messages by itself",
    ),
    ("follow_channel", "no announcement channels"),
    ("crosspost_message", "no announcement channels"),
    ("get_guild_join_requests", "people decide who is let in"),
    ("action_guild_join_request", "people decide who is let in"),
    ("get_invite_target_users", "whoever has the code may use it"),
    (
        "update_invite_target_users",
        "whoever has the code may use it",
    ),
    (
        "bulk_add_invite_target_users",
        "whoever has the code may use it",
    ),
    (
        "bulk_remove_invite_target_users",
        "whoever has the code may use it",
    ),
    ("add_invite_target_user", "whoever has the code may use it"),
    (
        "remove_invite_target_user",
        "whoever has the code may use it",
    ),
    (
        "update_guild_incident_actions",
        "part of Discord's raid alerts",
    ),
    ("get_guild_new_member_welcome", "no welcome screen"),
    ("get_guilds_onboarding", "no welcome screen"),
    ("put_guilds_onboarding", "no welcome screen"),
    ("get_guild_welcome_screen", "no welcome screen"),
    ("update_guild_welcome_screen", "no welcome screen"),
    ("get_guild_widget", "no widget for other websites"),
    ("update_guild_widget", "no widget for other websites"),
    (
        "get_guild_vanity_url",
        "the server has an address of its own",
    ),
    ("create_stage_instance", "no stage channels"),
    ("get_stage_instance", "no stage channels"),
    ("update_stage_instance", "no stage channels"),
    ("delete_stage_instance", "no stage channels"),
    ("list_guild_stickers", STICKERS),
    ("create_guild_sticker", STICKERS),
    ("get_guild_sticker", STICKERS),
    ("update_guild_sticker", STICKERS),
    ("delete_guild_sticker", STICKERS),
    ("list_sticker_packs", "those are Discord's own stickers"),
    ("get_sticker_pack", "those are Discord's own stickers"),
    ("get_sticker", STICKERS),
    (
        "get_soundboard_default_sounds",
        "those are Discord's own sounds",
    ),
    (
        "get_my_oauth2_authorization",
        "nobody signs in through Discord",
    ),
    ("get_public_keys", "nobody signs in through Discord"),
    (
        "get_openid_connect_userinfo",
        "nobody signs in through Discord",
    ),
    ("list_my_connections", "nobody signs in through Discord"),
    ("create_or_join_lobby", GAMES),
    ("create_lobby", GAMES),
    ("get_lobby", GAMES),
    ("edit_lobby", GAMES),
    ("delete_lobby", GAMES),
    ("leave_lobby", GAMES),
    ("bulk_update_lobby", GAMES),
    ("add_lobby_member", GAMES),
    ("update_lobby_message", GAMES),
    ("create_linked_lobby", GAMES),
    ("update_user_message_external", GAMES),
    ("partner_sdk", GAMES),
    ("bot_partner_sdk", GAMES),
];

const STICKERS: &str = "custom emoji and GIFs do the same";
const GAMES: &str = "part of Discord's kit for game makers";

/// An address no route knows answers with code 0 and this.
fn is_missing(status: StatusCode, body: &Value) -> bool {
    status == StatusCode::METHOD_NOT_ALLOWED
        || (status == StatusCode::NOT_FOUND && body["message"] == "404: Not Found")
}

/// What a bot gets that asks for something slim-m is not going to have.
async fn what_it_says(world: &World, bot: &str, operation: &Operation) -> String {
    let fill = |part: &str| match part {
        "{guild_id}" => world.guild.clone(),
        "{application_id}" => world.bot_id.clone(),
        "{channel_id}" => world.general.clone(),
        "{user_id}" => world.member_number(),
        part if part.starts_with('{') => "1".to_owned(),
        part => part.to_owned(),
    };
    let mut address: Vec<String> = operation.path.split('/').map(fill).collect();
    if let Some(at) = operation
        .path
        .split('/')
        .position(|part| part == "{message_id}")
    {
        let said = world.say(serde_json::json!({"content": "news"})).await;
        said["id"].as_str().unwrap().clone_into(&mut address[at]);
    }
    let body = match operation.method.as_str() {
        "GET" | "DELETE" => Value::Null,
        _ => serde_json::json!({}),
    };
    let reply = world
        .call_as(bot, &operation.method, &address.join("/"), body)
        .await;
    assert!(
        !is_missing(reply.status, &reply.body),
        "{} is not planned and yet has no answer",
        operation.id
    );
    match (reply.status.as_u16(), &reply.body) {
        (200, Value::Array(all)) if all.is_empty() => "an empty list".to_owned(),
        (200, body) => format!("`{body}`").replace(&world.guild, "..."),
        (status, body) => {
            let message = body["message"].as_str().unwrap_or_default();
            format!("{status}, code {}: {message}", body["code"])
        }
    }
}

/// Run with `--no-capture` to read the table; docs/discord-compat/operations.md is this output.
#[tokio::test]
async fn the_table_of_operations_is_up_to_date() {
    let world = World::start("coverage").await;
    let mut lines = vec![
        "| Operation | Address | State |".to_owned(),
        "| --- | --- | --- |".to_owned(),
    ];
    let mut counts = [0_usize; 4];
    let mut bot = String::new();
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
        let never = NEVER.iter().find(|(id, _)| operation.id.starts_with(id));
        if let Some((_, why)) = never {
            // No one bot may ask for this many things at once.
            if counts[3] % 16 == 0 {
                bot = make_bot(&world.app, &format!("asker{}", counts[3]), PLAIN)
                    .await
                    .0;
            }
            counts[3] += 1;
            let says = what_it_says(&world, &bot, operation).await;
            lines.push(format!(
                "| {} | `{} {}` | not planned: {why}; {says} |",
                operation.id, operation.method, operation.path
            ));
            continue;
        }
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
