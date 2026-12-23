// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one table of action groups the log can be filtered by. Every audited action belongs to at
//! least one, which `tests/it_spaces/admin_audit_search.rs` holds; an action may be in several.

/// Actions recorded outside the audited-route middleware.
pub const UNROUTED_ACTIONS: &[&str] = &[
    "module.auto_disable",
    "module.incompatible_disable",
    "space.export_download",
    "role.preview",
    "invite.revoke_members",
];

/// `(group name, its actions)`.
pub const GROUPS: &[(&str, &[&str])] = &[
    (
        "channels",
        &[
            "channel.create",
            "channel.reorder",
            "channel.update",
            "channel.delete",
            "channel.retention",
            "channel.room",
            "channel.canvas_export",
            "category.create",
            "category.update",
            "category.delete",
            "category.reorder",
        ],
    ),
    (
        "roles",
        &[
            "role.create",
            "role.reorder",
            "role.update",
            "role.delete",
            "role.assign",
            "role.unassign",
            "role.module_grant",
            "role.module_revoke",
            "role.preview",
        ],
    ),
    ("members", &["role.assign", "role.unassign"]),
    (
        "permissions",
        &[
            "channel.overwrites",
            "channel.overwrites_sync",
            "channel.overwrite_set",
            "channel.overwrite_clear",
            "category.overwrites",
            "category.overwrites_sync",
            "role.update",
            "role.module_grant",
            "role.module_revoke",
        ],
    ),
    (
        "invites",
        &["invite.create", "invite.revoke", "invite.revoke_members"],
    ),
    (
        "emoji",
        &[
            "emoji.create",
            "emoji.bulk_create",
            "emoji.delete",
            "soundboard.create",
            "soundboard.rename",
            "soundboard.delete",
        ],
    ),
    (
        "modules",
        &[
            "module.install",
            "module.install_file",
            "module.uninstall",
            "module.enable",
            "module.disable",
            "module.auto_disable",
            "module.incompatible_disable",
            "module.clear_storage",
            "module.connector_token",
            "module.schedule_channel",
            "module.call_audio_channels",
            "module.settings",
            "module.hook",
            "module_source.add",
            "module_source.remove",
        ],
    ),
    (
        "settings",
        &[
            "space.update",
            "space.join_gate",
            "space.uplink_test",
            "space.analytics",
            "space.retention",
            "space.canvas_cap",
            "space.afk",
            "space.video_limits",
            "space.screen_share",
            "space.attachment_limit",
            "space.media_compression",
            "space.link_previews",
            "space.server_logs_download",
            "space.setup_complete",
            "space.icon_set",
            "space.icon_clear",
            "space.banner_set",
            "space.banner_clear",
            "space.export",
            "space.export_download",
            "theme.delete",
            "theme.set_default",
        ],
    ),
    ("bots", &["bot.prefix"]),
];
