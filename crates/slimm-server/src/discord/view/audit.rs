// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Both native audit logs as Discord's one.
//!
//! Whoever may see the moderation history sees its acts; changes to the server itself come from
//! the admin log, which natively takes Manage Server, so a bot needs that as well for those.

use std::collections::BTreeMap;

use serde_json::{Value, json};
use slimm_discord::audit::{Change, Entry, act};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::time::iso;
use uuid::Uuid;

use super::View;
use crate::http::admin_audit::{AdminChangeDto, as_shown_to};
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::{Act, AuditLine, AuditSearch, ModerationLine};

/// What the moderation log calls an act, the reason that tells two of a name apart, and Discord's number.
const MODERATION: &[(&str, Option<&str>, u16)] = &[
    ("kick", None, act::MEMBER_KICK),
    // Turning a bot off is what taking one out of a server is on Discord.
    ("bot_revoke", None, act::MEMBER_KICK),
    ("remove", None, act::MEMBER_BAN_ADD),
    ("restore", None, act::MEMBER_BAN_REMOVE),
    ("timeout", None, act::MEMBER_UPDATE),
    ("timeout_cleared", None, act::MEMBER_UPDATE),
    ("nickname_set", None, act::MEMBER_UPDATE),
    ("nickname_clear", None, act::MEMBER_UPDATE),
    ("voice_silence", None, act::MEMBER_UPDATE),
    ("voice_move", None, act::MEMBER_MOVE),
    ("voice_kick", None, act::MEMBER_DISCONNECT),
    ("bot_create", None, act::BOT_ADD),
    ("webhook_create", None, act::WEBHOOK_CREATE),
    ("webhook_rename", None, act::WEBHOOK_UPDATE),
    ("webhook_rotate", None, act::WEBHOOK_UPDATE),
    ("webhook_revoke", None, act::WEBHOOK_DELETE),
    ("messages_deleted", None, act::MESSAGE_DELETE),
    ("message_pin_changed", Some("pinned"), act::MESSAGE_PIN),
    ("message_pin_changed", Some("unpinned"), act::MESSAGE_UNPIN),
    ("owner_handoff", None, act::GUILD_UPDATE),
];

/// The same for the admin log.
const ADMIN: &[(&str, u16)] = &[
    ("space.update", act::GUILD_UPDATE),
    ("space.afk", act::GUILD_UPDATE),
    ("space.icon_set", act::GUILD_UPDATE),
    ("space.icon_clear", act::GUILD_UPDATE),
    ("space.banner_set", act::GUILD_UPDATE),
    ("space.banner_clear", act::GUILD_UPDATE),
    ("channel.create", act::CHANNEL_CREATE),
    ("category.create", act::CHANNEL_CREATE),
    ("channel.update", act::CHANNEL_UPDATE),
    ("channel.room", act::CHANNEL_UPDATE),
    ("channel.overwrites", act::CHANNEL_UPDATE),
    ("channel.overwrites_sync", act::CHANNEL_UPDATE),
    ("category.update", act::CHANNEL_UPDATE),
    ("category.overwrites", act::CHANNEL_UPDATE),
    ("channel.delete", act::CHANNEL_DELETE),
    ("channel.private_thread", act::THREAD_CREATE),
    ("channel.thread_lock", act::THREAD_UPDATE),
    ("channel.thread_edit", act::THREAD_UPDATE),
    ("category.delete", act::CHANNEL_DELETE),
    ("channel.overwrite_set", act::OVERWRITE_UPDATE),
    ("channel.overwrite_clear", act::OVERWRITE_DELETE),
    ("role.assign", act::MEMBER_ROLE_UPDATE),
    ("role.unassign", act::MEMBER_ROLE_UPDATE),
    ("role.create", act::ROLE_CREATE),
    ("role.update", act::ROLE_UPDATE),
    ("role.delete", act::ROLE_DELETE),
    ("invite.create", act::INVITE_CREATE),
    ("invite.revoke", act::INVITE_DELETE),
    ("webhook.avatar", act::WEBHOOK_UPDATE),
    ("webhook.avatar_remove", act::WEBHOOK_UPDATE),
    ("emoji.create", act::EMOJI_CREATE),
    ("emoji.rename", act::EMOJI_UPDATE),
    ("emoji.delete", act::EMOJI_DELETE),
    ("soundboard.create", act::SOUND_CREATE),
    ("soundboard.rename", act::SOUND_UPDATE),
    ("soundboard.delete", act::SOUND_DELETE),
];

/// What slim-m calls a field that Discord has too.
const FIELDS: &[(&str, &str)] = &[
    ("name", "name"),
    ("topic", "topic"),
    ("slow_mode_seconds", "rate_limit_per_user"),
    ("user_limit", "user_limit"),
    ("category_id", "parent_id"),
    ("overwrites", "permission_overwrites"),
    ("locked", "locked"),
    ("invitable", "invitable"),
    ("permissions", "permissions"),
    ("mentionable", "mentionable"),
    ("hoist", "hoist"),
    ("color", "color"),
    ("color_rgb", "color"),
    ("afk_channel_id", "afk_channel_id"),
];

/// Which of the two logs somebody may read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct AuditSight {
    moderation: bool,
    admin: bool,
}

impl AuditSight {
    pub(crate) const ALL: Self = Self {
        moderation: true,
        admin: true,
    };

    pub(crate) fn of(rights: Permissions) -> Self {
        let moderation = rights.contains(Permissions::VIEW_MODERATION_HISTORY);
        Self {
            moderation,
            admin: moderation && rights.contains(Permissions::MANAGE_SERVER),
        }
    }

    pub(crate) fn is_blind(self) -> bool {
        !self.moderation
    }

    pub(crate) fn reads_admin(self) -> bool {
        self.admin
    }

    pub(crate) fn sees(self, line: &AuditLine) -> bool {
        match line {
            AuditLine::Moderation(_) => self.moderation,
            AuditLine::Admin(_) => self.admin,
        }
    }

    /// Asks for what may be read, and of that only acts with this number if there is one.
    pub(crate) fn search(self, kind: Option<u16>) -> AuditSearch {
        let wanted = |one: u16| kind.is_none_or(|kind| kind == one);
        let moderation = MODERATION
            .iter()
            .filter(|(_, _, number)| self.moderation && wanted(*number));
        let admin = ADMIN
            .iter()
            .filter(|(_, number)| self.admin && wanted(*number));
        AuditSearch {
            moderation: moderation
                .map(|(name, reason, _)| (*name, *reason))
                .collect(),
            admin: admin.map(|(name, _)| -> Act { (name, None) }).collect(),
            ..AuditSearch::default()
        }
    }
}

fn moderation_kind(line: &ModerationLine) -> Option<u16> {
    let fits = |reason: &Option<&str>| reason.is_none() || *reason == line.reason.as_deref();
    let found = MODERATION
        .iter()
        .find(|(name, reason, _)| *name == line.action && fits(reason));
    found.map(|(_, _, kind)| *kind)
}

/// Everybody a line names.
pub(crate) fn people_of(line: &AuditLine) -> Vec<Uuid> {
    let (actor, target) = match line {
        AuditLine::Moderation(line) => (line.actor_id, Some(line.subject_id.0)),
        AuditLine::Admin(line) => {
            let target = line.target_id.as_deref();
            let target = target.filter(|_| line.action.ends_with("assign"));
            let target = target.and_then(|id| Uuid::parse_str(id).ok());
            (line.actor_id, target)
        }
    };
    actor
        .map(|actor| actor.0)
        .into_iter()
        .chain(target)
        .collect()
}

/// What a line says apart from its number, who did it and which act it is.
#[derive(Default)]
struct Told {
    target: Option<Snowflake>,
    changes: Vec<Change>,
    options: BTreeMap<String, String>,
    reason: Option<String>,
}

fn options<const N: usize>(all: [(&str, String); N]) -> BTreeMap<String, String> {
    crate::arrange::map_of(all.map(|(key, value)| (key.to_owned(), value)))
}

impl View {
    /// These lines as entries, in the same order. Lines the bot may not see must be left out before.
    pub(crate) async fn audit_entries(&self, lines: Vec<AuditLine>) -> anyhow::Result<Vec<Entry>> {
        let admin = lines.iter().filter_map(|line| match line {
            AuditLine::Admin(line) => Some(line.clone()),
            AuditLine::Moderation(_) => None,
        });
        let state = &self.discord.app;
        let shown = as_shown_to(state, self.bot(), admin.collect()).await;
        // The error itself was logged where it was turned into an answer.
        let shown = shown.map_err(|_| anyhow::anyhow!("the admin log could not be read"))?;
        let mut shown = shown.into_iter();
        let mut entries = Vec::with_capacity(lines.len());
        for line in lines {
            let id = line.number();
            let (actor, kind, told) = match line {
                AuditLine::Moderation(line) => {
                    let Some(kind) = moderation_kind(&line) else {
                        continue;
                    };
                    (line.actor_id, kind, self.moderation_act(line).await?)
                }
                AuditLine::Admin(line) => {
                    let Some(shown) = shown.next() else {
                        continue;
                    };
                    let kind = ADMIN.iter().find(|(name, _)| *name == line.action);
                    let Some((_, kind)) = kind else {
                        continue;
                    };
                    (line.actor_id, *kind, self.admin_act(&shown).await?)
                }
            };
            entries.push(Entry {
                id,
                action_type: kind,
                user_id: match actor {
                    Some(actor) => Some(self.ids().user(actor).await?),
                    None => None,
                },
                target_id: told.target,
                changes: told.changes,
                options: told.options,
                reason: told.reason,
            });
        }
        Ok(entries)
    }

    /// A channel the bot sees, or saw before it was deleted. Libraries stumble over an entry
    /// without one, so 0 stands for a channel the bot is not told of.
    async fn audit_place(&self, channel: Option<ChannelId>) -> anyhow::Result<Snowflake> {
        let Some(channel) = channel else {
            return Ok(Snowflake(0));
        };
        let store = self.store();
        match store
            .viewed_channel_before_delete(self.bot(), channel)
            .await?
        {
            true => self.ids().channel(channel).await,
            false => Ok(Snowflake(0)),
        }
    }

    async fn moderation_act(&self, line: ModerationLine) -> anyhow::Result<Told> {
        let mut told = Told {
            target: Some(self.ids().user(line.subject_id).await?),
            ..Told::default()
        };
        let until = |until: Option<i64>| until.map(iso);
        match line.action.as_str() {
            "kick" | "remove" => told.reason = line.reason,
            "timeout" => {
                let until = json!(until(line.until));
                told.changes = vec![Change::to("communication_disabled_until", until)];
                told.reason = line.reason;
            }
            "timeout_cleared" => {
                let until = json!(until(line.until));
                told.changes = vec![Change::from("communication_disabled_until", until)];
            }
            // The name is gone once its account is.
            "nickname_set" => {
                told.changes = vec![match line.reason {
                    Some(name) => Change::to("nick", json!(name)),
                    None => Change::of("nick"),
                }];
            }
            "nickname_clear" => told.changes = vec![Change::of("nick")],
            "voice_silence" => {
                let words = line.reason.unwrap_or_default();
                let (state, reason) = match words.split_once(": ") {
                    Some((state, reason)) => (state, Some(reason.to_owned())),
                    None => (words.as_str(), None),
                };
                let is = |word: &str| !state.starts_with("neither") && state.contains(word);
                told.changes = vec![
                    Change::to("mute", is("muted")),
                    Change::to("deaf", is("deafened")),
                ];
                told.reason = reason;
            }
            "voice_move" => {
                let to = line.reason.as_deref().and_then(|r| r.split_once(" to "));
                let to = to.and_then(|(_, to)| Uuid::parse_str(to).ok());
                let place = self.audit_place(to.map(ChannelId)).await?;
                told.target = None;
                told.options =
                    options([("channel_id", place.to_string()), ("count", "1".to_owned())]);
            }
            "voice_kick" => {
                told.target = None;
                told.options = options([("count", "1".to_owned())]);
            }
            "messages_deleted" => {
                let place = self.audit_place(line.channel_id).await?;
                let count = line.amount.unwrap_or(1).to_string();
                told.options = options([("channel_id", place.to_string()), ("count", count)]);
            }
            "message_pin_changed" => {
                let place = self.audit_place(line.channel_id).await?;
                let message = match line.message_id {
                    Some(message) if place.0 != 0 => self.ids().message(message).await?,
                    _ => Snowflake(0),
                };
                told.options = options([
                    ("channel_id", place.to_string()),
                    ("message_id", message.to_string()),
                ]);
            }
            "owner_handoff" => {
                told.changes = vec![Change::to("owner_id", json!(told.target))];
                told.target = Some(self.guild_id().await?);
            }
            webhook if webhook.starts_with("webhook_") => {
                told.target = Some(self.webhook_id(line.subject_id.0).await?);
                if webhook == "webhook_rename" {
                    told.changes = vec![Change::of("name")];
                }
            }
            _ => {}
        }
        Ok(told)
    }

    async fn admin_act(&self, line: &AdminChangeDto) -> anyhow::Result<Told> {
        let target = line.target_id.as_deref();
        let target = target.and_then(|id| Uuid::parse_str(id).ok());
        let params = &line.detail["params"];
        let (area, what) = line.action.split_once('.').unwrap_or_default();
        let mut told = Told {
            changes: changed_fields(&line.detail),
            ..Told::default()
        };
        told.target = match (area, target) {
            ("space", _) => Some(self.guild_id().await?),
            ("channel" | "category", Some(id)) => Some(self.ids().channel(ChannelId(id)).await?),
            ("role", Some(id)) if what.ends_with("assign") => {
                Some(self.ids().user(UserId(id)).await?)
            }
            ("role", Some(id)) => Some(self.ids().role(RoleId(id)).await?),
            ("webhook", Some(id)) => Some(self.ids().out(Kind::Webhook, id).await?),
            ("emoji", Some(id)) => Some(self.ids().out(Kind::Emoji, id).await?),
            ("soundboard", Some(id)) => Some(self.ids().out(Kind::Sound, id).await?),
            _ => None,
        };
        match line.action.as_str() {
            "webhook.avatar" | "webhook.avatar_remove" => {
                told.changes = vec![Change::of("avatar_hash")];
            }
            "space.icon_set" | "space.icon_clear" => told.changes = vec![Change::of("icon_hash")],
            "space.banner_set" | "space.banner_clear" => {
                told.changes = vec![Change::of("banner_hash")];
            }
            "role.assign" => told.changes = vec![self.role_change("$add", params).await?],
            "role.unassign" => told.changes = vec![self.role_change("$remove", params).await?],
            "channel.overwrite_set" | "channel.overwrite_clear" => {
                told.changes = Vec::new();
                told.options = self.overwrite_options(params).await?;
            }
            "invite.create" | "invite.revoke" => {
                // The log keeps only the start of a code, and nothing of the rest.
                let code = json!(line.target_id);
                let unknown = ["channel_id", "max_age", "max_uses", "temporary", "uses"];
                told.changes = unknown.map(Change::of).into();
                told.changes.push(match what {
                    "create" => Change::to("code", code),
                    _ => Change::from("code", code),
                });
            }
            _ => {}
        }
        Ok(told)
    }

    async fn role_change(&self, key: &str, params: &Value) -> anyhow::Result<Change> {
        let id = params["role_id"].as_str().map(Uuid::parse_str);
        let Some(Ok(id)) = id else {
            return Ok(Change::to(key, json!([])));
        };
        let role = self.roles().await?.iter().find(|role| role.id.0 == id);
        let name = role.map_or("", |role| role.name.as_str());
        let number = self.ids().role(RoleId(id)).await?;
        Ok(Change::to(key, json!([{"id": number, "name": name}])))
    }

    async fn overwrite_options(&self, params: &Value) -> anyhow::Result<BTreeMap<String, String>> {
        let id = params["id"]
            .as_str()
            .and_then(|id| Uuid::parse_str(id).ok());
        let is_role = params["kind"].as_str() != Some("member");
        let number = match id {
            Some(id) if is_role => self.ids().role(RoleId(id)).await?,
            Some(id) => self.ids().user(UserId(id)).await?,
            None => Snowflake(0),
        };
        let kind = if is_role { "0" } else { "1" };
        let mut all = options([("id", number.to_string()), ("type", kind.to_owned())]);
        let roles = self.roles().await?;
        if let Some(role) = roles.iter().find(|role| is_role && Some(role.id.0) == id) {
            all.insert("role_name".to_owned(), role.name.clone());
        }
        Ok(all)
    }
}

/// The log keeps which fields were sent and the new name, not what they were before.
fn changed_fields(detail: &Value) -> Vec<Change> {
    let sent = detail["fields"].as_array().into_iter().flatten();
    let known = sent.filter_map(Value::as_str).filter_map(|field| {
        let (_, key) = FIELDS.iter().find(|(ours, _)| *ours == field)?;
        Some(*key)
    });
    let change = |key: &str| match (key, detail["name"].as_str()) {
        ("name", Some(name)) => Change::to("name", name),
        _ => Change::of(key),
    };
    let mut changes = Vec::new();
    for change in known.map(change) {
        // Two fields here can be one there, as a colour and the nearest one beside it.
        if !changes.contains(&change) {
            changes.push(change);
        }
    }
    changes
}
