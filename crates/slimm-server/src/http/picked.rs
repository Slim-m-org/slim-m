// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! People, roles and channels picked in a bot's menu or form: what a member may pick, and
//! what a menu shows to an app that has no list of its own to pick from.

use std::collections::HashSet;

use uuid::Uuid;

use super::error::ApiError;
use crate::components::form::{FieldKind, MAX_PICKED};
use crate::components::select::{MAX_OPTIONS, Select, SelectOption};
use crate::components::{MAX_LABEL_CHARS, channel_kind_fits};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::Store;

const NOT_OFFERED: ApiError = ApiError::BadRequest("a choice is not one this field offers");

/// Whom a message is shown to. A menu lists nothing its readers could not find themselves.
#[derive(Clone, Copy)]
pub(super) enum Readers {
    /// Everybody in the channel, now and later.
    All,
    Only(UserId),
}

/// `values` as ids in one spelling, once `person` may pick each of them and none stands twice.
pub(super) async fn checked(
    store: &Store,
    person: UserId,
    (kind, channel_kinds): (FieldKind, &[String]),
    values: &[String],
) -> Result<Vec<String>, ApiError> {
    let mut seen = HashSet::new();
    let mut ids = Vec::with_capacity(values.len());
    for value in values {
        let id = Uuid::parse_str(value).map_err(|_| NOT_OFFERED)?;
        if !seen.insert(id) || !can_pick(store, person, (kind, channel_kinds), id).await? {
            return Err(NOT_OFFERED);
        }
        ids.push(id.to_string());
    }
    Ok(ids)
}

/// Whether `id` is something of `kind`, and `person` may know of it.
async fn can_pick(
    store: &Store,
    person: UserId,
    (kind, channel_kinds): (FieldKind, &[String]),
    id: Uuid,
) -> anyhow::Result<bool> {
    if matches!(kind, FieldKind::Person | FieldKind::PersonOrRole)
        && store.is_member(UserId(id)).await?
    {
        return Ok(true);
    }
    if matches!(kind, FieldKind::Role | FieldKind::PersonOrRole) {
        let roles = store.list_roles().await?;
        return Ok(roles.iter().any(|role| role.id.0 == id));
    }
    let channel = ChannelId(id);
    let sees = Permissions::VIEW_CHANNEL;
    if kind != FieldKind::Channel || !store.has_permission(person, channel, sees).await? {
        return Ok(false);
    }
    let found = store.channel(channel).await?;
    Ok(found.is_some_and(|found| channel_kind_fits(channel_kinds, &found.kind)))
}

/// Gives each of `menus` that picks people, roles or channels its first options. Only an app
/// that cannot pick from its own list shows them, and they never widen what may be picked.
pub(super) async fn fill<'a>(
    store: &Store,
    bot: UserId,
    readers: Readers,
    menus: impl Iterator<Item = &'a mut Select>,
) -> anyhow::Result<()> {
    for menu in menus {
        let Some(kind) = menu.picks else { continue };
        let mut found = Vec::new();
        if matches!(kind, FieldKind::Person | FieldKind::PersonOrRole) {
            found = people(store).await?;
        }
        if matches!(kind, FieldKind::Role | FieldKind::PersonOrRole) {
            // Apps know the roles somebody holds; the whole list is for role managers.
            let roles = store.list_roles_with_member_counts().await?.into_iter();
            let held = roles.filter(|one| one.member_count > 0 && !one.role.is_everyone);
            found.extend(held.map(|one| (one.role.id.0, one.role.name)));
        }
        if kind == FieldKind::Channel {
            found = channels(store, bot, readers, &menu.channel_kinds).await?;
        }
        found.truncate(MAX_OPTIONS);
        menu.options = found.into_iter().map(option).collect();
    }
    Ok(())
}

fn option((id, name): (Uuid, String)) -> SelectOption {
    SelectOption {
        label: name.chars().take(MAX_LABEL_CHARS).collect(),
        value: id.to_string(),
        description: None,
    }
}

async fn people(store: &Store) -> anyhow::Result<Vec<(Uuid, String)>> {
    let first = store.list_members(None, i64::from(MAX_PICKED)).await?;
    let ids: Vec<UserId> = first.iter().map(|one| one.id).collect();
    let mut nicknames = store.nicknames_for(&ids).await?;
    let named = first.into_iter().map(|one| {
        let name = nicknames.remove(&one.id).unwrap_or(one.display_name);
        (one.id.0, name)
    });
    Ok(named.collect())
}

/// For a public message what anybody may see, and of that only what the bot sees itself.
async fn channels(
    store: &Store,
    bot: UserId,
    readers: Readers,
    kinds: &[String],
) -> anyhow::Result<Vec<(Uuid, String)>> {
    let (viewer, open_only) = match readers {
        Readers::All => (bot, true),
        Readers::Only(person) => (person, false),
    };
    let all = store.visible_channels_with_permissions(viewer).await?;
    let shown = all.into_iter().filter(|(channel, _, restricted)| {
        !(open_only && *restricted)
            && channel.parent_message_id.is_none()
            && !channel.name.is_empty()
            && channel_kind_fits(kinds, &channel.kind)
    });
    Ok(shown
        .map(|(channel, _, _)| (channel.id.0, channel.name))
        .collect())
}
