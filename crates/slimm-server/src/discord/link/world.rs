// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord server as it is now: read once, then kept up by its events.

use std::collections::HashMap;
use std::time::Instant;

use serde_json::{Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound;
use slimm_discord::inbound_space::{Channel, Guild, Rule};
use slimm_discord::permissions::VIEW_CHANNEL;
use slimm_discord::reach::Reach;
use slimm_discord_reader::{ReadError, Source};

pub(super) const ADD_REACTIONS: u64 = 1 << 6;
pub(super) const MANAGE_WEBHOOKS: u64 = 1 << 29;
pub(super) const SEND_MESSAGES: u64 = 1 << 11;
pub(super) const SEND_IN_THREADS: u64 = 1 << 38;
pub(super) const MENTION_EVERYONE: u64 = 1 << 17;

pub(super) struct World {
    raw: Value,
    pub guild: Guild,
    pub reach: Reach,
    pub roles: HashMap<Snowflake, u64>,
    /// Channels and threads that are not archived.
    pub channels: HashMap<Snowflake, Channel>,
    /// The bot with its roles there, once somebody asked.
    pub bot: Option<(Snowflake, Vec<Snowflake>)>,
    /// Until when somebody is timed out there, as far as anybody asked or an event said; 0 is not.
    timeouts: HashMap<Snowflake, i64>,
    /// When it was last said who somebody is there.
    heard_of: HashMap<Snowflake, Instant>,
}

impl World {
    pub async fn read(source: &dyn Source) -> Result<Self, ReadError> {
        let raw = source.guild().await?;
        let mut channels = source.channels().await?;
        channels.extend(source.active_threads().await?);
        Self::of(raw, &channels)
            .ok_or_else(|| ReadError::Unavailable("Discord sent no server".to_owned()))
    }

    fn of(raw: Value, channels: &[Value]) -> Option<Self> {
        let guild = Guild::read(&raw)?;
        let channels = channels.iter().filter_map(Channel::read);
        Some(Self {
            reach: Reach::of(&guild),
            roles: guild.roles.iter().map(|r| (r.id, r.permissions)).collect(),
            channels: channels.map(|channel| (channel.id, channel)).collect(),
            guild,
            raw,
            bot: None,
            timeouts: HashMap::new(),
            heard_of: HashMap::new(),
        })
    }

    /// Takes the timeout out of a membership, which is null for somebody who is not there.
    pub fn set_member(&mut self, person: Snowflake, member: &Value) {
        let until = member["communication_disabled_until"].as_str();
        let until = until.and_then(slimm_discord::time::parse).unwrap_or(0);
        self.timeouts.insert(person, until);
        self.heard_of.insert(person, Instant::now());
    }

    /// Until when somebody is timed out there, as far as anybody knows.
    pub fn timeout_of(&self, person: Snowflake) -> i64 {
        self.timeouts.get(&person).copied().unwrap_or(0)
    }

    /// `None` when nobody has asked in this session.
    pub fn heard_of(&self, person: Snowflake) -> Option<Instant> {
        self.heard_of.get(&person).copied()
    }

    fn reread(&mut self) {
        if let Some(guild) = Guild::read(&self.raw) {
            self.reach = Reach::of(&guild);
            self.roles = guild.roles.iter().map(|r| (r.id, r.permissions)).collect();
            self.guild = guild;
        }
    }

    pub fn set_role(&mut self, role: &Value) {
        self.drop_role(&role["id"]);
        if let Some(roles) = self.raw["roles"].as_array_mut() {
            roles.push(role.clone());
        }
        self.reread();
    }

    pub fn drop_role(&mut self, id: &Value) {
        if let Some(roles) = self.raw["roles"].as_array_mut() {
            roles.retain(|role| role["id"] != *id);
        }
        self.reread();
    }

    /// The server's own fields; an event about them has no roles sometimes.
    pub fn set_guild(&mut self, now: &Value) {
        for (name, value) in now.as_object().into_iter().flatten() {
            if name != "channels" && name != "threads" && name != "members" {
                self.raw[name] = value.clone();
            }
        }
        self.reread();
    }

    pub fn set_emoji(&mut self, emoji: &Value) {
        self.raw["emojis"] = json!(inbound::list(emoji));
        self.reread();
    }

    pub fn animated(&self) -> std::collections::HashSet<Snowflake> {
        let animated = self.guild.emoji.iter().filter(|emoji| emoji.animated);
        animated.map(|emoji| emoji.id).collect()
    }

    /// The channel whose rules hold in a channel or thread.
    pub fn head_of(&self, id: Snowflake) -> Snowflake {
        let thread = self.channels.get(&id).filter(|c| c.is_thread());
        thread.and_then(|thread| thread.parent).unwrap_or(id)
    }

    pub fn rules(&self, id: Snowflake) -> &[Rule] {
        let head = self.channels.get(&self.head_of(id));
        head.map_or(&[], |channel| &channel.rules)
    }

    /// Whether somebody with these roles may do `needed` in a channel there.
    pub fn may(
        &self,
        (person, roles): (Option<Snowflake>, &[Snowflake]),
        channel: Snowflake,
        needed: u64,
    ) -> bool {
        let needed = needed | VIEW_CHANNEL;
        self.reach.rights(person, roles, self.rules(channel)) & needed == needed
    }

    /// The same for the bot. Nobody knows yet counts as yes: Discord says no by itself.
    pub fn bot_may(&self, channel: Snowflake, needed: u64) -> bool {
        let bot = self.bot.as_ref();
        bot.is_none_or(|(id, roles)| self.may((Some(*id), roles), channel, needed))
    }

    pub fn is_forum(&self, id: Snowflake) -> bool {
        self.channels
            .get(&id)
            .is_some_and(|channel| matches!(channel.kind, 15 | 16))
    }

    /// The largest file somebody may upload, which grows with the server's boosts.
    pub fn file_limit(&self) -> u64 {
        const MIB: u64 = 1024 * 1024;
        match self.raw["premium_tier"].as_u64() {
            Some(2) => 50 * MIB,
            Some(3) => 100 * MIB,
            _ => 10 * MIB,
        }
    }
}
