// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether everybody who reads a channel on one side reads it on the other as well.
//!
//! Somebody reads a channel because of one role at most, and is kept from it because of one
//! role at most. So whoever reads here and not there shows up with two roles or fewer, and
//! going through all pairs is exact. Roles that say the same on both sides count as one.

use std::collections::HashMap;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound_space::Rule;
use slimm_discord::permissions::{ADMINISTRATOR, VIEW_CHANNEL};
use slimm_discord::reach::{READ_MESSAGE_HISTORY, Reach};
use uuid::Uuid;

use crate::permissions::Permissions;
use crate::store::discord_link::{Side, Sight};

const READING: u64 = VIEW_CHANNEL | READ_MESSAGE_HISTORY;

/// Who decides in one channel, on both sides.
pub(super) struct Both<'a> {
    pub reach: &'a Reach,
    /// Every role of the Discord server with its rights in the whole of it.
    pub roles_there: &'a HashMap<Snowflake, u64>,
    pub rules: &'a [Rule],
    pub guild: Snowflake,
    pub here: &'a Sight,
    pub key: &'a [u8; 32],
}

/// One role as both sides know it; one of them may not know it at all.
#[derive(Debug, Clone, Copy)]
struct Role {
    there: Option<Snowflake>,
    here: Option<Uuid>,
}

impl Both<'_> {
    /// Whether nobody gets to read on the other side what `from` keeps from them. Only
    /// administrators are left out: they read everything on their own side.
    pub fn is_open(&self, from: Side) -> bool {
        let roles = self.roles(from);
        let gets_more = |roles: &[Role]| {
            let there: Vec<_> = roles.iter().filter_map(|role| role.there).collect();
            let here: Vec<_> = roles.iter().filter_map(|role| role.here).collect();
            self.gets_more(from, (None, &there), (None, &here))
        };
        if gets_more(&[]) {
            return false;
        }
        let of_roles = roles.iter().enumerate().any(|(n, one)| {
            gets_more(&[*one]) || roles[n + 1..].iter().any(|two| gets_more(&[*one, *two]))
        });
        !of_roles && !self.somebody_gets_more(from)
    }

    fn gets_more(
        &self,
        from: Side,
        (person, there): (Option<Snowflake>, &[Snowflake]),
        (user, here): (Option<crate::ids::UserId>, &[Uuid]),
    ) -> bool {
        let there = self.reach.rights(person, there, self.rules);
        let here = self.here.rights(user, here);
        let sees = here.contains(Permissions::VIEW_CHANNEL);
        match from {
            Side::Discord => {
                sees && !here.contains(Permissions::ADMINISTRATOR) && there & READING != READING
            }
            // Whoever sees the channel there gets every new message, with or without its history.
            Side::Here => there & VIEW_CHANNEL != 0 && there & ADMINISTRATOR == 0 && !sees,
        }
    }

    fn somebody_gets_more(&self, from: Side) -> bool {
        self.here.people.iter().any(|one| {
            let as_there = |role: &Snowflake| role.imported_uuid(Kind::Role, self.key);
            let here: Vec<Uuid> = match one.is_member {
                true => one.roles.iter().map(|role| role.0).collect(),
                false => one.roles_there.iter().map(as_there).collect(),
            };
            let there = (one.there, &one.roles_there[..]);
            self.gets_more(from, there, (one.user, &here))
        })
    }

    /// One role for each way of being treated, of those people on the reading side can have.
    fn roles(&self, from: Side) -> Vec<Role> {
        let ours = |there: &Snowflake| {
            let id = there.imported_uuid(Kind::Role, self.key);
            self.here.roles.contains_key(&id).then_some(id)
        };
        let mut roles: Vec<Role> = self
            .roles_there
            .keys()
            .filter(|role| **role != self.guild)
            .map(|role| Role {
                there: Some(*role),
                here: ours(role),
            })
            .collect();
        if from == Side::Discord {
            roles.retain(|role| role.here.is_some());
            let known: Vec<_> = roles.iter().filter_map(|role| role.here).collect();
            let own = self.here.roles.keys();
            let own = own.filter(|id| **id != self.here.everyone && !known.contains(id));
            roles.extend(own.map(|id| Role {
                there: None,
                here: Some(*id),
            }));
        }
        let mut ways = HashMap::new();
        for role in roles {
            ways.entry(self.way(role)).or_insert(role);
        }
        ways.into_values().collect()
    }

    fn way(&self, role: Role) -> [u64; 5] {
        let sees = |rights: Permissions| {
            let bits = Permissions::VIEW_CHANNEL.union(Permissions::ADMINISTRATOR);
            rights.intersect(bits).bits() as u64
        };
        let mut way = [0; 5];
        if let Some(there) = role.there {
            let rights = self.roles_there.get(&there).copied().unwrap_or(0);
            way[0] = rights & (READING | ADMINISTRATOR);
            let mut rules = self.rules.iter().filter(|r| r.is_role && r.target == there);
            if let Some(rule) = rules.next() {
                way[1] = rule.allow & READING;
                way[2] = rule.deny & READING;
            }
        }
        if let Some(here) = role.here {
            let rights = self.here.roles.get(&here).copied();
            let rule = self.here.rule_of(here);
            way[3] = sees(rights.unwrap_or(Permissions::NONE)) | 1 << 40;
            way[4] = sees(rule.allow) | sees(rule.deny) << 32;
        }
        way
    }
}

#[cfg(test)]
mod tests {
    use slimm_discord::inbound_space::Guild;

    use super::*;

    const KEY: [u8; 32] = [7; 32];
    const GUILD: Snowflake = Snowflake(1);
    const HELPER: Snowflake = Snowflake(2);
    const MUTED: Snowflake = Snowflake(3);
    const ADMIN: Snowflake = Snowflake(4);

    fn guild(everyone: u64) -> Guild {
        let role = |id: u64, rights: u64| serde_json::json!({ "id": id.to_string(), "name": "r", "permissions": rights.to_string() });
        let raw = serde_json::json!({ "id": "1", "name": "g",
            "roles": [role(1, everyone), role(2, 0), role(3, 0), role(4, ADMINISTRATOR)] });
        Guild::read(&raw).unwrap()
    }

    fn rule(target: Snowflake, allow: u64, deny: u64) -> Rule {
        Rule {
            is_role: true,
            target,
            allow,
            deny,
        }
    }

    /// (seen by everyone here, rules here as target, allows, denies)
    fn check(from: Side, there: (u64, &[Rule]), here: (bool, &[(Uuid, bool)])) -> bool {
        let guild = guild(there.0);
        let everyone = Uuid::from_u128(99);
        let view = |is_on: bool| match is_on {
            true => Permissions::VIEW_CHANNEL,
            false => Permissions::NONE,
        };
        let of = |role: Snowflake| role.imported_uuid(Kind::Role, &KEY);
        let roles = [
            (everyone, view(here.0)),
            (of(HELPER), Permissions::NONE),
            (of(MUTED), Permissions::NONE),
            (of(ADMIN), Permissions::ADMINISTRATOR),
        ];
        let sight = Sight::made_of(everyone, &roles, here.1);
        let roles_there = guild.roles.iter().map(|r| (r.id, r.permissions)).collect();
        Both {
            reach: &Reach::of(&guild),
            roles_there: &roles_there,
            rules: there.1,
            guild: GUILD,
            here: &sight,
            key: &KEY,
        }
        .is_open(from)
    }

    #[test]
    fn the_same_rules_are_open_both_ways() {
        for from in [Side::Discord, Side::Here] {
            assert!(check(from, (READING, &[]), (true, &[])));
            let there = [rule(GUILD, 0, VIEW_CHANNEL), rule(HELPER, VIEW_CHANNEL, 0)];
            let helper = HELPER.imported_uuid(Kind::Role, &KEY);
            let here = [(Uuid::from_u128(99), false), (helper, true)];
            assert!(check(from, (READING, &there), (true, &here)));
        }
    }

    #[test]
    fn more_readers_close_only_the_way_to_them() {
        let shut = [rule(GUILD, 0, VIEW_CHANNEL)];
        assert!(!check(Side::Discord, (READING, &shut), (true, &[])));
        assert!(check(Side::Here, (READING, &shut), (true, &[])));
        let here = [(Uuid::from_u128(99), false)];
        assert!(check(Side::Discord, (READING, &[]), (true, &here)));
        assert!(!check(Side::Here, (READING, &[]), (true, &here)));
        // One role that is kept out on the other side alone is enough.
        let muted = [rule(MUTED, 0, VIEW_CHANNEL)];
        assert!(!check(Side::Discord, (READING, &muted), (true, &[])));
    }

    #[test]
    fn two_roles_of_which_one_opens_and_one_shuts_are_found() {
        // Discord lets in whoever one role lets in; here the role that shuts wins.
        let there = [
            rule(GUILD, 0, VIEW_CHANNEL),
            rule(HELPER, VIEW_CHANNEL, 0),
            rule(MUTED, 0, VIEW_CHANNEL),
        ];
        let of = |role: Snowflake| role.imported_uuid(Kind::Role, &KEY);
        let here = [
            (Uuid::from_u128(99), false),
            (of(HELPER), true),
            (of(MUTED), false),
        ];
        assert!(!check(Side::Here, (READING, &there), (true, &here)));
        assert!(check(Side::Discord, (READING, &there), (true, &here)));
    }

    #[test]
    fn a_history_hidden_there_is_not_shown_here() {
        assert!(!check(Side::Discord, (VIEW_CHANNEL, &[]), (true, &[])));
        assert!(check(Side::Here, (VIEW_CHANNEL, &[]), (true, &[])));
    }
}
