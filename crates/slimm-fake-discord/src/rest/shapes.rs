// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's JSON for the server, its roles, channels and threads.

use serde_json::{Value, json};

use crate::messages::is_pinned;
use crate::parts::emoji_name;
use crate::seed::{iso, mix, ms_of};
use crate::world::{Chan, Form, World};

/// Administrator, and a few of the sets real servers have.
const ROLE_POWERS: [u64; 12] = [
    8,
    0x20 | 0x10 | 0x1000_0000,
    0x2 | 0x4 | 0x2000 | 0x100_0000_0000,
    0,
    0x40_0000 | 0x80_0000 | 0x100_0000,
    0x400,
    0x4000 | 0x8000,
    0x2_0000,
    0,
    0,
    0x1_0000_0000_0000,
    0,
];
/// The last one is writing in threads.
const EVERYONE: u64 = 0x40_0000_0000
    | 0x1
    | 0x40
    | 0x400
    | 0x800
    | 0x4000
    | 0x8000
    | 0x1_0000
    | 0x10_0000
    | 0x20_0000
    | 0x400_0000;
const COLORS: [u32; 6] = [0, 0xff_0000, 0x00_ff00, 0x2e_86c1, 0x12_3456, 0xf1_c40f];

fn role_name(at: usize) -> String {
    match at {
        0 => "Admin".into(),
        1 | 7 => "Moderator".into(),
        9 => "🌸 ｆｌｏｗｅｒ".into(),
        11 => "Booster".into(),
        _ => format!("Role {at}"),
    }
}

fn role_json(world: &World, at: usize) -> Value {
    let color = COLORS[at % COLORS.len()];
    json!({
        "id": world.roles[at].to_string(),
        "name": role_name(at),
        "color": color,
        "colors": { "primary_color": color, "secondary_color": null, "tertiary_color": null },
        "hoist": at.is_multiple_of(3),
        "icon": null,
        "unicode_emoji": if at == 3 { json!("🎨") } else { Value::Null },
        "position": world.roles.len() - at,
        "permissions": ROLE_POWERS[at].to_string(),
        "managed": at == 11,
        "mentionable": at.is_multiple_of(2),
        "flags": 0,
        "tags": if at == 11 { json!({ "premium_subscriber": null }) } else { json!({}) },
    })
}

pub fn guild_json(world: &World) -> Value {
    let mut roles = vec![json!({
        "id": world.guild.to_string(), "name": "@everyone", "color": 0, "hoist": false, "icon": null,
        "colors": { "primary_color": 0, "secondary_color": null, "tertiary_color": null },
        "unicode_emoji": null, "position": 0, "permissions": EVERYONE.to_string(), "managed": false,
        "mentionable": false, "flags": 0,
    })];
    roles.extend((0..world.roles.len()).map(|at| role_json(world, at)));
    let emoji: Vec<Value> = world.emoji.iter().enumerate().map(emoji_json).collect();
    let stickers: Vec<Value> = world
        .stickers
        .iter()
        .enumerate()
        .map(sticker_json)
        .collect();
    json!({
        "id": world.guild.to_string(),
        "name": "Made-up Server ✨",
        "icon": "0123456789abcdef0123456789abcdef",
        "splash": null, "discovery_splash": null, "banner": null,
        "description": "A place that never was",
        "owner_id": world.people.id(0).to_string(),
        "afk_channel_id": world.channels[17].id.to_string(),
        "afk_timeout": 900,
        "verification_level": 2,
        "default_message_notifications": 1,
        "explicit_content_filter": 2,
        "features": ["COMMUNITY", "NEWS"],
        "mfa_level": 1,
        "system_channel_id": world.channels[6].id.to_string(),
        "system_channel_flags": 0,
        "rules_channel_id": world.channels[4].id.to_string(),
        "public_updates_channel_id": world.channels[19].id.to_string(),
        "vanity_url_code": null, "premium_tier": 2, "premium_subscription_count": 9,
        "preferred_locale": "en-US", "nsfw_level": 0, "premium_progress_bar_enabled": true,
        "approximate_member_count": world.people.count,
        "roles": roles, "emojis": emoji, "stickers": stickers,
    })
}

fn emoji_json((at, id): (usize, &u64)) -> Value {
    json!({
        "id": id.to_string(), "name": emoji_name(at), "roles": [], "require_colons": true,
        "managed": false, "animated": false, "available": true,
    })
}

fn sticker_json((at, id): (usize, &u64)) -> Value {
    json!({
        "id": id.to_string(), "name": format!("sticker {at}"), "tags": "wave", "type": 2,
        "format_type": 1, "description": "made up", "available": true,
    })
}

fn overwrites(world: &World, chan: &Chan) -> Vec<Value> {
    let rule = |id: u64, kind: u8, allow: u64, deny: u64| json!({ "id": id.to_string(), "type": kind, "allow": allow.to_string(), "deny": deny.to_string() });
    let staff = world.channels[3].id;
    if chan.id == staff || chan.parent == Some(staff) {
        return vec![
            rule(world.guild, 0, 0, 0x400),
            rule(world.roles[1], 0, 0x400, 0),
            rule(world.people.id(8), 1, 0x400, 0x800),
        ];
    }
    if matches!(chan.name.as_str(), "rules" | "announcements") {
        return vec![rule(world.guild, 0, 0, 0x800)];
    }
    Vec::new()
}

pub fn channel_json(world: &World, chan: &Chan) -> Value {
    if chan.is_thread() {
        return thread_json(world, chan);
    }
    let last = chan
        .size
        .checked_sub(1)
        .map(|n| world.id_at(chan, n).to_string());
    let mut value = json!({
        "id": chan.id.to_string(), "type": chan.kind, "guild_id": world.guild.to_string(),
        "name": chan.name, "position": chan.position, "permission_overwrites": overwrites(world, chan),
        "parent_id": chan.parent.map(|p| p.to_string()), "flags": 0, "nsfw": chan.name == "age-restricted",
    });
    match chan.kind {
        0 | 5 => {
            value["topic"] = json!(format!(
                "All about {} <#{}>, ask <@{}>",
                chan.name,
                chan.id,
                world.people.id(3)
            ));
            value["last_message_id"] = json!(last);
            value["rate_limit_per_user"] = json!(if chan.name == "help" { 30 } else { 0 });
            value["default_auto_archive_duration"] = json!(4320);
        }
        2 | 13 => {
            value["bitrate"] = json!(64000);
            value["user_limit"] = json!(if chan.kind == 13 { 1000 } else { 12 });
            value["rtc_region"] = Value::Null;
            value["last_message_id"] = json!(last);
        }
        15 | 16 => {
            value["topic"] = json!("Ask here. ".repeat(60));
            value["available_tags"] = json!([
                { "id": "11", "name": "solved", "moderated": true, "emoji_id": null, "emoji_name": "✅" },
                { "id": "12", "name": "open", "moderated": false, "emoji_id": null, "emoji_name": null },
            ]);
            value["default_reaction_emoji"] = json!({ "emoji_id": null, "emoji_name": "👍" });
            value["default_forum_layout"] = json!(1);
            value["default_sort_order"] = Value::Null;
        }
        _ => {}
    }
    mark_pins(world, chan, &mut value);
    value
}

/// The time of the last pin; without one Discord leaves the field out.
fn mark_pins(world: &World, chan: &Chan, value: &mut Value) {
    let last = (0..chan.size)
        .rev()
        .find(|n| is_pinned(world, chan, *n) && !world.is_deleted(chan, *n));
    if let Some(n) = last {
        value["last_pin_timestamp"] = json!(iso(ms_of(world.id_at(chan, n)) + 3_600_000));
    }
}

pub fn archived_at(world: &World, chan: &Chan) -> u64 {
    ms_of(world.id_at(chan, chan.size - 1)) + 86_400_000
}

fn thread_json(world: &World, chan: &Chan) -> Value {
    let roll = mix(&[chan.id]);
    // The first message, or the line that points at it, is not counted.
    let said = chan.size - u64::from(!matches!(chan.form, Form::Bare | Form::Private));
    let mut value = json!({
        "id": chan.id.to_string(), "type": chan.kind, "guild_id": world.guild.to_string(),
        "parent_id": chan.parent.map(|p| p.to_string()), "name": chan.name,
        "owner_id": world.people.id(roll % world.people.count).to_string(),
        "last_message_id": world.id_at(chan, chan.size - 1).to_string(),
        "message_count": said, "total_message_sent": said, "member_count": 3,
        "rate_limit_per_user": 0, "flags": u8::from(roll.is_multiple_of(50)) * 2,
        "thread_metadata": {
            "archived": chan.archived, "locked": roll.is_multiple_of(6), "auto_archive_duration": 1440,
            "archive_timestamp": iso(archived_at(world, chan)), "create_timestamp": iso(ms_of(chan.id)),
        },
    });
    mark_pins(world, chan, &mut value);
    if chan.kind == 12 {
        value["thread_metadata"]["invitable"] = json!(true);
    }
    if chan.form == Form::Post {
        value["applied_tags"] = json!([if roll.is_multiple_of(2) { "11" } else { "12" }]);
    }
    value
}
