// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a menu of people, roles or channels shows to an app that has no list of its own to pick
//! from. What may be picked is judged in `form_choices`.

use uuid::Uuid;

use super::form_choices::{Wanted, kind_of};
use crate::components::MAX_LABEL_CHARS;
use crate::components::form::{ChannelKind, FieldKind, MAX_CHOSEN};
use crate::components::select::{MAX_OPTIONS, Select, SelectOption};
use crate::ids::UserId;
use crate::store::Store;

/// Whom a message is shown to. A menu lists nothing its readers could not find themselves.
#[derive(Clone, Copy)]
pub(super) enum Readers {
    /// Everybody in the channel, now and later.
    All,
    Only(UserId),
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
        if matches!(kind, FieldKind::People | FieldKind::PeopleAndRoles) {
            found = people(store).await?;
        }
        if matches!(kind, FieldKind::Roles | FieldKind::PeopleAndRoles) {
            // Apps know the roles somebody holds; the whole list is for role managers.
            let roles = store.list_roles_with_member_counts().await?.into_iter();
            let held = roles.filter(|one| one.member_count > 0 && !one.role.is_everyone);
            found.extend(held.map(|one| (one.role.id.0, one.role.name)));
        }
        if kind == FieldKind::Channels {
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
    let first = store.list_members(None, i64::from(MAX_CHOSEN)).await?;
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
    channel_kinds: &[ChannelKind],
) -> anyhow::Result<Vec<(Uuid, String)>> {
    let (viewer, open_only) = match readers {
        Readers::All => (bot, true),
        Readers::Only(person) => (person, false),
    };
    let wanted = Wanted {
        kind: FieldKind::Channels,
        channel_kinds,
    };
    let all = store.visible_channels_with_permissions(viewer).await?;
    let shown = all.into_iter().filter(|(channel, _, restricted)| {
        !(open_only && *restricted)
            && channel.parent_message_id.is_none()
            && !channel.name.is_empty()
            && wanted.takes(kind_of(channel))
    });
    Ok(shown
        .map(|(channel, _, _)| (channel.id.0, channel.name))
        .collect())
}
