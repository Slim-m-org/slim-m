// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bot provisioning, command registration and permissioning, in call order:
//! create, list, register commands as the bot itself, read both ways,
//! repermission, revoke - order matters since a revoked token can no longer
//! call `setBotCommands`, and `setBotPermissions`/`revokeBot` both need a
//! live bot.
//!
//! Runs near the end of the script, after the member-facing cases, because
//! creating a bot adds a member and nothing earlier should have to account for
//! it.

use serde_json::json;
use slimm_server::ids::UserId;
use slimm_server::store::NewCommand;

use crate::response_contract::world::{Contract, Payload};

use super::{PNG, text};

pub(crate) async fn bot_calls(c: &mut Contract, root: &str, channel: &str) {
    let created = c
        .json(
            "createBot",
            "POST",
            "/bots",
            root,
            json!({ "username": "helper-bot", "display_name": "Helper" }),
        )
        .await;
    c.get("listBots", "/bots", root).await;
    c.get("getSuggestedBotPrefix", "/bots/suggested-prefix", root)
        .await;

    let bot_id = text(&created["bot"], "user_id");
    let bot_token = text(&created, "token");
    let bot_uuid = uuid::Uuid::parse_str(&bot_id).unwrap();
    c.state
        .hub
        .presence()
        .connect(slimm_server::ids::UserId(bot_uuid));

    c.json(
        "setBotCommands",
        "PUT",
        "/bots/commands",
        &bot_token,
        json!({
            "prefix": "!",
            "commands": [
                { "name": "ping", "description": "check if I'm alive" },
                {
                    "name": "sources",
                    "description": "pick a store",
                    "options": [{ "name": "source", "required": true, "choices": ["steam", "gog"] }]
                }
            ]
        }),
    )
    .await;
    c.get(
        "getMemberPermissions",
        &format!("/members/{bot_id}/permissions"),
        &bot_token,
    )
    .await;
    c.get(
        "getMemberPermissions",
        &format!("/members/{bot_id}/permissions?channel_id={channel}"),
        &bot_token,
    )
    .await;
    c.get("getBotCommands", &format!("/bots/{bot_id}/commands"), root)
        .await;
    c.get(
        "listChannelBotCommands",
        &format!("/channels/{channel}/bot-commands"),
        root,
    )
    .await;

    let anchor = c
        .json(
            "sendMessage",
            "POST",
            &format!("/channels/{channel}/messages"),
            root,
            json!({ "id": uuid::Uuid::now_v7().to_string(), "content": "!ping" }),
        )
        .await;
    c.json(
        "sendEphemeralMessage",
        "POST",
        &format!("/channels/{channel}/ephemeral-messages"),
        &bot_token,
        json!({ "in_reply_to_id": text(&anchor, "id"), "content": "pong, only you" }),
    )
    .await;

    let with_buttons = c
        .json(
            "sendMessage",
            "POST",
            &format!("/channels/{channel}/messages"),
            &bot_token,
            json!({
                "id": uuid::Uuid::now_v7().to_string(),
                "content": "pick one",
                "components": [{ "buttons": [
                    { "label": "Yes", "style": "primary", "custom_id": "yes" },
                    { "label": "Docs", "style": "link", "url": "https://example.com" }
                ]}]
            }),
        )
        .await;
    let message_id = text(&with_buttons, "id");
    let press_id = uuid::Uuid::now_v7().to_string();
    c.json(
        "pressMessageButton",
        "POST",
        &format!("/channels/{channel}/messages/{message_id}/interactions"),
        root,
        json!({ "id": press_id, "custom_id": "yes" }),
    )
    .await;
    let form_press = uuid::Uuid::now_v7().to_string();
    c.json(
        "pressMessageButton",
        "POST",
        &format!("/channels/{channel}/messages/{message_id}/interactions"),
        root,
        json!({ "id": form_press, "custom_id": "yes" }),
    )
    .await;
    c.json(
        "openInteractionForm",
        "POST",
        &format!("/channels/{channel}/interactions/{form_press}/form"),
        &bot_token,
        json!({
            "custom_id": "survey",
            "title": "Remind me",
            "fields": [{ "custom_id": "what", "label": "What" }]
        }),
    )
    .await;
    c.json(
        "submitInteractionForm",
        "POST",
        &format!("/channels/{channel}/interactions/{form_press}/submit"),
        root,
        json!({ "id": uuid::Uuid::now_v7().to_string(), "fields": { "what": "tea" } }),
    )
    .await;
    c.json(
        "setMessageComponents",
        "PUT",
        &format!("/channels/{channel}/messages/{message_id}/components"),
        &bot_token,
        json!({ "components": [], "interaction_id": press_id }),
    )
    .await;
    c.bare(
        "acknowledgeInteraction",
        "POST",
        &format!("/channels/{channel}/interactions/{press_id}/ack"),
        &bot_token,
    )
    .await;
    c.json(
        "setBotUi",
        "PUT",
        "/bots/ui",
        &bot_token,
        json!({ "message_menu": [{ "id": "translate", "label": "Translate" }] }),
    )
    .await;
    c.get(
        "listChannelBotUi",
        &format!("/channels/{channel}/bot-ui"),
        root,
    )
    .await;
    c.json(
        "useBotUiEntry",
        "POST",
        &format!("/channels/{channel}/bot-ui/{bot_id}/interactions"),
        root,
        json!({
            "id": uuid::Uuid::now_v7().to_string(),
            "surface": "message_menu",
            "entry_id": "translate",
            "message_id": message_id,
        }),
    )
    .await;

    watch_session_calls(c, root, &bot_token).await;
    app_command_calls(c, channel, root, (&bot_id, &bot_token)).await;

    c.json(
        "setBotPermissions",
        "PATCH",
        &format!("/bots/{bot_id}/permissions"),
        root,
        json!({ "permissions": 0 }),
    )
    .await;
    c.json(
        "setBotPrefix",
        "PATCH",
        &format!("/bots/{bot_id}/prefix"),
        root,
        json!({ "prefix": "~" }),
    )
    .await;
    for (kind, upload, delete) in [
        ("avatar", "uploadBotAvatar", "deleteBotAvatar"),
        ("banner", "uploadBotBanner", "deleteBotBanner"),
        (
            "call-tile-picture",
            "uploadBotCallTilePicture",
            "deleteBotCallTilePicture",
        ),
    ] {
        let path = format!("/bots/{bot_id}/{kind}");
        let png = Payload::Bytes(PNG.to_vec());
        c.call(upload, "POST", &path, Some(root), png).await;
        c.bare(delete, "DELETE", &path, root).await;
    }
    c.bare(
        "reissueBotToken",
        "POST",
        &format!("/bots/{bot_id}/token"),
        root,
    )
    .await;
    c.bare("revokeBot", "POST", &format!("/bots/{bot_id}/revoke"), root)
        .await;
}

/// A bot runs a watch session in a voice channel of its own and a member reads it.
/// The command is seeded into the store: only the Discord-shaped API, which is not in this
/// schema, registers one. Nobody answers the suggestion, so its list is the empty one.
async fn app_command_calls(
    c: &mut Contract,
    channel: &str,
    root: &str,
    (bot_id, bot_token): (&str, &str),
) {
    let asked = json!({"name": "roll", "description": "Rolls a die", "type": 1, "options": [
        {"type": 4, "name": "sides", "description": "How many", "autocomplete": true},
    ]});
    let new = NewCommand {
        kind: 1,
        name: "roll".to_owned(),
        body: asked.to_string(),
    };
    let bot = UserId(bot_id.parse().unwrap());
    c.state
        .store
        .put_discord_command(bot, true, &new)
        .await
        .unwrap();
    // A command is refused unless its bot listens, and here no bot is connected.
    let _listening = c.state.hub.listening_bots().listen(bot, true, false);
    let base = format!("/channels/{channel}/app-commands");
    let offered = c.get("listAppCommands", &base, root).await;
    let command = text(&offered[0], "id");
    let press = uuid::Uuid::now_v7().to_string();
    let sides = json!({"name": "sides", "type": 4, "value": 6});
    c.json(
        "runAppCommand",
        "POST",
        &format!("{base}/{command}/run"),
        root,
        json!({ "id": press, "options": [sides] }),
    )
    .await;
    c.json(
        "suggestAppCommandOption",
        "POST",
        &format!("{base}/{command}/suggestions"),
        root,
        json!({ "options": [{ "name": "sides", "type": 4, "value": 6, "focused": true }] }),
    )
    .await;
    let private = c
        .json(
            "sendEphemeralMessage",
            "POST",
            &format!("/channels/{channel}/ephemeral-messages"),
            bot_token,
            json!({ "interaction_id": press, "content": "you rolled 4" }),
        )
        .await;
    let id = text(&private, "id");
    c.json(
        "replaceEphemeralMessage",
        "PUT",
        &format!("/channels/{channel}/ephemeral-messages/{id}"),
        bot_token,
        json!({ "content": "you rolled 5" }),
    )
    .await;
}

async fn watch_session_calls(c: &mut Contract, root: &str, bot_token: &str) {
    let room = c
        .json(
            "createChannel",
            "POST",
            "/channels",
            root,
            json!({ "name": "watch-room", "kind": "voice" }),
        )
        .await;
    let room_id = text(&room, "id");
    let uri = format!("/channels/{room_id}/watch-session");
    c.bare(
        "sendVoiceHeartbeat",
        "POST",
        &format!("/channels/{room_id}/voice/heartbeat"),
        bot_token,
    )
    .await;
    c.json(
        "setWatchSession",
        "PUT",
        &uri,
        bot_token,
        json!({
            "item_id": "item-1",
            "title": "A Film",
            "duration_ms": 5_400_000,
            "playing": true,
            "position_ms": 60_000,
        }),
    )
    .await;
    c.json(
        "tickWatchSession",
        "POST",
        &format!("{uri}/tick"),
        bot_token,
        json!({ "playing": true, "position_ms": 65_000 }),
    )
    .await;
    c.bare(
        "mintVoiceToken",
        "POST",
        &format!("/channels/{room_id}/voice/token"),
        root,
    )
    .await;
    c.bare(
        "sendVoiceHeartbeat",
        "POST",
        &format!("/channels/{room_id}/voice/heartbeat"),
        root,
    )
    .await;
    c.json(
        "reportWatchViewing",
        "PUT",
        &format!("{uri}/viewing"),
        root,
        json!({ "direct": true }),
    )
    .await;
    c.get("getWatchSession", &uri, root).await;
    c.bare("endWatchSession", "DELETE", &uri, bot_token).await;
}
