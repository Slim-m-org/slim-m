// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! People who leave, come back, are banned or get another nickname after the server was made.

use std::collections::HashMap;

use serde_json::json;

use super::Fake;

/// By their place in the list of people, except nicknames, which are by Discord's number.
#[derive(Default)]
pub(super) struct Moves {
    banned: HashMap<u64, bool>,
    away: HashMap<u64, bool>,
    nicks: HashMap<u64, Option<String>>,
}

impl Moves {
    pub fn nick_of(&self, user: u64) -> Option<&Option<String>> {
        self.nicks.get(&user)
    }
}

impl Fake {
    pub(super) fn is_away(&self, who: u64) -> bool {
        let now = self.changes().people.away.get(&who).copied();
        now.unwrap_or_else(|| self.world().people.has_left(who))
    }

    pub(super) fn is_banned(&self, who: u64) -> bool {
        let now = self.changes().people.banned.get(&who).copied();
        now.unwrap_or_else(|| self.world().people.is_banned(who))
    }

    fn leaves(&self, who: u64) {
        self.changes().people.away.insert(who, true);
        let user = self.world().people.user(who);
        self.tell("GUILD_MEMBER_REMOVE", json!({ "user": user }));
    }

    /// Person `who` goes.
    pub fn leave(&self, who: u64) {
        self.leaves(who);
    }

    /// Comes, or comes back, without the roles of the first time.
    pub fn join(&self, who: u64) {
        self.changes().people.away.insert(who, false);
        self.set_member_roles(self.world().people.id(who), &[]);
        let mut member = self.member_now(who);
        member["user"] = self.world().people.user(who);
        self.tell("GUILD_MEMBER_ADD", member);
    }

    /// Bans a person, who is thrown out by that.
    pub fn ban(&self, who: u64) {
        self.ban_quietly(who);
        let user = self.world().people.user(who);
        self.tell("GUILD_BAN_ADD", json!({ "user": user }));
        self.leaves(who);
    }

    /// Bans a person while nobody listens.
    pub fn ban_quietly(&self, who: u64) {
        let mut changes = self.changes();
        changes.people.banned.insert(who, true);
        changes.people.away.insert(who, true);
    }

    pub fn unban(&self, who: u64) {
        self.changes().people.banned.insert(who, false);
        let user = self.world().people.user(who);
        self.tell("GUILD_BAN_REMOVE", json!({ "user": user }));
    }

    /// Without an event; [`Fake::announce_member`] sends one.
    pub fn set_nick(&self, who: u64, nick: Option<&str>) {
        let user = self.world().people.id(who);
        let nick = nick.map(str::to_owned);
        self.changes().people.nicks.insert(user, nick);
    }
}
