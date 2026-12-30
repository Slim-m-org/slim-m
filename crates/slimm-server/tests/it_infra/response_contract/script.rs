// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One pass over the whole documented surface, in dependency order: claim the
//! deployment, invite a second account, then build the channel, message,
//! attachment, poll, pin and reaction state each later call needs.
//!
//! Ordering is not incidental. Reactions, an attachment and a poll are all in
//! place before `listMessages` and `sync` run, so the `Message` shape those
//! two validate is the fully populated one rather than a bare text row; and
//! the account-destroying calls (`logout`, `deleteAccount`, `resetPassword`)
//! run last, against accounts nothing else still needs.

use serde_json::{Value, json};

use super::world::{Contract, Payload};

mod admin_recovery;
mod bots;
mod connectors;
mod content;
mod content_canvas_batch;
mod content_channel_kinds;
mod content_dm_calls;
mod content_emoji;
mod content_group_dm_calls;
mod content_media_slots;
mod content_messages_window;
mod content_roles;
mod content_taken_back;
mod debug_logs;
mod discord_import;
mod discord_link;
mod dock;
mod exports;
mod farewell;
mod gifs;
mod join_checks;
mod link_preview;
mod member_account;
mod members_bulk;
mod module_rooms;
mod notification_schedule_calls;
mod people;
mod push_invite_calls;
mod read_state;
mod refusals;
mod screen_stamps;
mod soundboard;
mod space_banner;
mod space_icon;
mod space_settings;
mod space_themes;
mod steam_link;
mod threads;
mod totp_calls;
mod trial_calls;
mod upload_sessions;
mod voice_history;
mod voice_session_calls;
mod web_apps;
mod webhooks;

use content::{channel_calls, message_calls};
use content_dm_calls::dm_call_ring_calls;
use content_emoji::emoji_calls;
use content_group_dm_calls::group_dm_calls;
use content_media_slots::{
    canvas_export_call, canvas_more_calls, canvas_read_calls, media_slot_calls, object_lock_calls,
};
use content_messages_window::bulk_delete_by_author_call;
use content_roles::{overwrite_calls, role_calls};
use debug_logs::debug_log_calls;
use discord_link::discord_link_calls;
use dock::dock_calls;
use farewell::farewell_calls;
use gifs::gif_calls;
use link_preview::link_preview_calls;
use module_rooms::module_room_calls;
use people::{moderation_calls, profile_calls, safety_calls};
use push_invite_calls::{channel_retention_calls, invite_calls, push_calls};
use screen_stamps::screen_stamp_calls;
use soundboard::soundboard_calls;
use space_banner::banner_calls;
use space_icon::icon_calls;
use space_settings::space_settings_calls;
use space_themes::space_theme_calls;
use steam_link::steam_link_calls;
use threads::thread_calls;
use upload_sessions::upload_session_calls;
use voice_history::voice_history_calls;
use web_apps::web_app_calls;

const PASSWORD: &str = "a-long-enough-password";
/// A 16x16 PNG's signature and header chunks, which is all the server reads of an upload.
pub(super) const PNG: [u8; 57] = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10, 0x08, 0x06, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x49, 0x44, 0x41, 0x54, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x49, 0x45, 0x4E, 0x44, 0x00, 0x00, 0x00, 0x00,
];
pub(super) const THUMBS_UP: &str = "%F0%9F%91%8D";

pub(super) fn text(value: &Value, field: &str) -> String {
    value[field]
        .as_str()
        .unwrap_or_else(|| panic!("expected a string `{field}` in {value}"))
        .to_owned()
}

pub(super) fn signup(username: &str, device: &str, invite: Option<&str>) -> Value {
    json!({
        "username": username,
        "display_name": username,
        "password": PASSWORD,
        "device_name": device,
        "invite_code": invite,
    })
}

pub async fn run(c: &mut Contract) {
    c.call("getHealth", "GET", "/healthz", None, Payload::None)
        .await;
    c.call("getVersion", "GET", "/version", None, Payload::None)
        .await;
    c.call(
        "proveIdentity",
        "POST",
        "/identity/proof",
        None,
        Payload::Json(json!({ "challenge": "AAECAwQFBgcICQoLDA0ODw==" })),
    )
    .await;

    // The first account through registration claims the deployment and is its
    // administrator, so everything below that needs a privilege has one.
    let admin = c
        .call(
            "register",
            "POST",
            "/auth/register",
            None,
            Payload::Json(signup("admin", "laptop", None)),
        )
        .await;
    let admin_token = text(&admin, "access_token");
    let root = admin_token.as_str();
    let admin_id = text(&admin, "user_id");

    let invite = c
        .json(
            "createInvite",
            "POST",
            "/invites",
            root,
            json!({ "max_uses": 6 }),
        )
        .await;
    let code = text(&invite, "code");
    c.get("listInvites", "/invites", root).await;
    c.call(
        "checkInvite",
        "GET",
        &format!("/invites/{code}/check"),
        None,
        Payload::None,
    )
    .await;
    c.call(
        "checkUsername",
        "POST",
        "/auth/username/check",
        None,
        Payload::Json(json!({ "username": "root" })),
    )
    .await;

    let bob = c
        .call(
            "register",
            "POST",
            "/auth/register",
            None,
            Payload::Json(signup("bob", "phone", Some(&code))),
        )
        .await;
    let bob_access = text(&bob, "access_token");
    let bob_token = bob_access.as_str();
    let bob_id = text(&bob, "user_id");

    let second = c
        .call(
            "login",
            "POST",
            "/auth/login",
            None,
            Payload::Json(json!({
                "username": "bob", "password": PASSWORD, "device_name": "tablet"
            })),
        )
        .await;
    c.call(
        "refresh",
        "POST",
        "/auth/refresh",
        None,
        Payload::Json(json!({ "refresh_token": text(&second, "refresh_token") })),
    )
    .await;
    c.bare("createWsTicket", "POST", "/auth/ws-ticket", root)
        .await;

    banner_calls(c, root, &code).await;
    icon_calls(c, root, &code).await;
    upload_session_calls(c, root).await;
    exports::export_calls(c, root).await;
    space_settings_calls(c, root).await;

    profile_calls(c, root, &admin_id, &bob_id).await;
    safety_calls(c, root, bob_token, &bob_id).await;

    let (channel, dm_channel) = channel_calls(c, root, bob_token, &bob_id).await;
    dm_call_ring_calls(c, root, bob_token, &dm_channel).await;
    group_dm_calls(c, root, bob_token, &bob_id).await;
    gif_calls(c, root).await;
    let upstream = c.upstream.clone();
    link_preview_calls(c, root, &upstream).await;
    dock_calls(c, root, &admin_id, &channel).await;
    connectors::connector_calls(c, root).await;
    module_room_calls(c, root, &channel).await;
    web_app_calls(c, root, &channel).await;
    let message = message_calls(c, root, &channel).await;
    bulk_delete_by_author_call(c, root, bob_token, &bob_id, &channel).await;
    thread_calls(c, root, &channel, &message, &bob_id).await;
    channel_retention_calls(c, root, &channel).await;
    emoji_calls(c, root).await;
    soundboard_calls(c, root).await;
    screen_stamp_calls(c, root, &admin_id, bob_token, &bob_id, &channel).await;
    space_theme_calls(c, root).await;
    moderation_calls(c, root, bob_token, &message).await;

    // Turned on after real history exists, so `stats` is populated, not zeros.
    c.json(
        "updateSpaceAnalytics",
        "PATCH",
        "/space/analytics",
        root,
        json!({"enabled": true}),
    )
    .await;

    c.bare("getSpaceStorage", "GET", "/space/storage", root)
        .await;
    c.bare("listAdminAlerts", "GET", "/space/alerts", root)
        .await;
    c.json(
        "setAdminAlertsMuted",
        "PUT",
        "/space/alerts/mute",
        root,
        json!({"muted": false}),
    )
    .await;
    c.bare("getDataKeyStatus", "GET", "/space/data-key", root)
        .await;
    c.bare("listAdminAuditLog", "GET", "/space/audit-log", root)
        .await;
    debug_log_calls(c, root, bob_token).await;
    discord_link_calls(c, bob_token, &bob_id).await;
    steam_link_calls(c, bob_token, &bob_id).await;
    c.bare("listMyLinkedAccounts", "GET", "/me/links", bob_token)
        .await;
    c.bare(
        "listUserLinkedAccounts",
        "GET",
        &format!("/users/{bob_id}/links"),
        root,
    )
    .await;
    c.bare("unlinkDiscord", "DELETE", "/me/links/discord", bob_token)
        .await;
    c.bare("unlinkSlack", "DELETE", "/me/links/slack", bob_token)
        .await;

    c.json(
        "sync",
        "POST",
        "/sync",
        root,
        json!({ "scopes": [{ "channel_id": channel, "after_seq": 0 }] }),
    )
    .await;
    voice_history_calls(c, root, &channel, &admin_id).await;

    push_calls(c, root, &channel, &bob_id).await;
    invite_calls(c, root, bob_token).await;
    discord_import::discord_import_calls(c, root).await;
    // Last: a refusal leaves no state behind.
    refusals::refusal_calls(c, bob_token, &admin_id, &code).await;
    farewell_calls(c, root, &bob_id, &code, &channel).await;
}
