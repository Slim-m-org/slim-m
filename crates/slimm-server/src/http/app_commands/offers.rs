// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which registered commands one member may use in one channel.

use std::collections::{HashMap, HashSet};

use slimm_discord::command::{CHAT, Command};
use slimm_discord::interaction::OptionValue;
use slimm_discord::permissions;
use uuid::Uuid;

use super::may_use;
use crate::arrange::Arrange as _;
use crate::discord::commands::wire;
use crate::discord::ids::Ids;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{CommandRun, DM_CHANNEL_KIND, StoredCommand};

pub(super) struct Offer {
    pub(super) id: Uuid,
    pub(super) bot_id: UserId,
    pub(super) bot_name: String,
    pub(super) command: Command,
    in_guild: bool,
    /// Whether it is on offer in a private conversation.
    is_private: bool,
    /// Whether the name alone means this bot; another bot's is written `name@bot`.
    pub(super) by_name: bool,
}

impl Offer {
    /// Whether the bot has a session that gets the command, now or when it comes back to it.
    pub(super) fn is_heard(&self, state: &AppState) -> bool {
        let bots = state.hub.listening_bots();
        bots.hears(self.bot_id, self.is_private)
    }

    pub(super) fn run(&self, options: Vec<OptionValue>) -> CommandRun {
        CommandRun {
            id: self.id,
            name: self.command.name.clone(),
            kind: self.command.kind,
            in_guild: self.in_guild,
            options,
            target_user: None,
            target_message: None,
        }
    }
}

/// Everything on offer to `person` in `channel_id`; nothing where they may not write.
pub(super) async fn offered(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
) -> anyhow::Result<Vec<Offer>> {
    offered_as(state, person, channel_id, None).await
}

/// [`offered`], or of it only what has this `name`.
async fn offered_as(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
    name: Option<&str>,
) -> anyhow::Result<Vec<Offer>> {
    if state.hub.listening_bots().is_closed() {
        return Ok(Vec::new());
    }
    let store = &state.store;
    let registered = store.all_discord_commands().await?;
    let mut all: Vec<&StoredCommand> = registered
        .iter()
        .filter(|one| name.is_none_or(|name| one.name == name))
        .collect();
    if all.is_empty() {
        return Ok(Vec::new());
    }
    let Some(rights) = may_use(state, person, channel_id).await? else {
        return Ok(Vec::new());
    };
    let Some(channel) = store.channel(channel_id).await? else {
        return Ok(Vec::new());
    };
    let private = channel.kind == DM_CHANNEL_KIND;
    let working = store.bots_with_discord_commands().await?;
    all.retain(|one| working.contains(&one.bot_id));
    let names = bots_here(state, channel_id, &all).await?;
    let mut taken = HashSet::new();
    let mut fitting = Vec::new();
    for stored in all {
        let Some(bot_name) = names.get(&stored.bot_id) else {
            continue;
        };
        if private && stored.in_guild {
            continue;
        }
        // The server's own come first, and hide a global one of the same name.
        if !taken.insert((stored.bot_id, stored.kind, stored.name.clone())) {
            continue;
        }
        let command = wire(Ids(store), stored).await?;
        if fits(&command, private) {
            fitting.push((stored, bot_name.clone(), command));
        }
    }
    // Settled before the person's own rights: what they may not run must not run elsewhere.
    let holders = holders(fitting.iter().map(|(stored, ..)| *stored));
    let allowed = fitting
        .into_iter()
        .filter(|(_, _, command)| allows(command, rights));
    let offers = allowed.map(|(stored, bot_name, command)| Offer {
        id: stored.id,
        by_name: holders.get(&(stored.kind, stored.name.clone())) == Some(&stored.bot_id),
        bot_id: stored.bot_id,
        bot_name,
        in_guild: stored.in_guild,
        is_private: private,
        command,
    });
    Ok(offers.collect())
}

/// Which bot each name belongs to: the one that has had it longest.
fn holders<'a>(
    commands: impl Iterator<Item = &'a StoredCommand>,
) -> HashMap<(i64, String), UserId> {
    let mut first = HashMap::new();
    for one in commands {
        let since = (one.created_at, one.id, one.bot_id);
        first
            .entry((one.kind, one.name.clone()))
            .and_modify(|known| *known = since.min(*known))
            .or_insert(since);
    }
    let bots = first.into_iter().map(|(name, (.., bot))| (name, bot));
    bots.collect()
}

/// The names of the bots with commands that are members here, see the channel and are not timed out.
async fn bots_here(
    state: &AppState,
    channel_id: ChannelId,
    commands: &[&StoredCommand],
) -> anyhow::Result<HashMap<UserId, String>> {
    let store = &state.store;
    let mut bots: Vec<UserId> = commands.iter().map(|command| command.bot_id).collect();
    bots.arrange();
    bots.dedup();
    let silenced = store.timed_out_among_until(&bots).await?;
    let mut names = HashMap::new();
    for bot in bots.into_iter().filter(|bot| !silenced.contains_key(bot)) {
        if store.is_member(bot).await?
            && store
                .has_permission(bot, channel_id, Permissions::VIEW_CHANNEL)
                .await?
            && let Some(profile) = store.user_profile(bot).await?
        {
            names.insert(bot, profile.display_name);
        }
    }
    Ok(names)
}

/// Whether the bot meant the command for this kind of place.
fn fits(command: &Command, private: bool) -> bool {
    const GUILD: u64 = 0;
    const BOT_DM: u64 = 1;
    let place = if private { BOT_DM } else { GUILD };
    match command.contexts.as_ref().and_then(|list| list.as_array()) {
        Some(list) => list.iter().any(|one| one.as_u64() == Some(place)),
        None => !private || command.dm_permission,
    }
}

/// Holds a member to the rights the bot set for the command, as Discord does by default.
fn allows(command: &Command, rights: Permissions) -> bool {
    let Some(needed) = command.default_member_permissions.as_deref() else {
        return true;
    };
    let held = permissions::resolved(rights.bits());
    if held & permissions::ADMINISTRATOR != 0 {
        return true;
    }
    match needed.parse::<u64>() {
        // Zero is Discord's way to say administrators only.
        Ok(0) | Err(_) => false,
        Ok(needed) => held & needed == needed,
    }
}

pub(super) async fn find(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
    id: Uuid,
) -> Result<Offer, ApiError> {
    let known = state.store.discord_command(id).await?;
    let known = known.ok_or(ApiError::NotFound("command not found"))?;
    let offers = offered_as(state, person, channel_id, Some(&known.name)).await?;
    let found = offers.into_iter().find(|offer| offer.id == id);
    found.ok_or(ApiError::NotFound("command not found"))
}

/// The typed command called `name`. Two bots may both have it: `name@bot` says which,
/// and without that the one that had it first answers. `None` when that bot is not here.
pub(super) async fn named(
    state: &AppState,
    person: UserId,
    channel_id: ChannelId,
    name: &str,
) -> anyhow::Result<Option<Offer>> {
    let name = name.to_lowercase();
    let (name, bot) = match name.split_once('@') {
        Some((name, bot)) => match state.store.live_user_id_by_username(bot).await? {
            Some(bot) => (name, Some(bot)),
            None => return Ok(None),
        },
        None => (name.as_str(), None),
    };
    let asked_for = |offer: &Offer| match bot {
        Some(bot) => bot == offer.bot_id,
        None => offer.by_name,
    };
    let offers = offered_as(state, person, channel_id, Some(name)).await?;
    let mut fitting = offers.into_iter().filter(|offer| {
        offer.command.kind == CHAT && offer.command.name == name && asked_for(offer)
    });
    Ok(fitting.next())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_name_belongs_to_the_bot_that_had_it_first() {
        let command = |bot: u128, name: &str, in_guild, created_at| StoredCommand {
            id: Uuid::from_u128(bot),
            bot_id: UserId(Uuid::from_u128(bot)),
            in_guild,
            kind: 1,
            name: name.to_owned(),
            body: String::new(),
            version: Uuid::nil(),
            created_at,
        };
        let all = [
            command(1, "ban", true, 20),
            command(2, "ban", false, 10),
            command(1, "kick", true, 5),
        ];
        let holders = holders(all.iter());
        let of = |name: &str| holders[&(1, name.to_owned())].0.as_u128();
        assert_eq!((of("ban"), of("kick")), (2, 1));
    }

    #[test]
    fn a_command_keeps_to_its_places_and_its_people() {
        let command = |value| serde_json::from_value::<Command>(value).unwrap();
        assert!(fits(&command(json!({"contexts": [0]})), false));
        assert!(!fits(&command(json!({"contexts": [0]})), true));
        assert!(!fits(&command(json!({"dm_permission": false})), true));
        let member = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        let ban = command(json!({"default_member_permissions": "4"}));
        assert!(!allows(&ban, member));
        assert!(allows(&command(json!({})), member));
        assert!(!allows(
            &command(json!({"default_member_permissions": "0"})),
            member
        ));
    }
}
