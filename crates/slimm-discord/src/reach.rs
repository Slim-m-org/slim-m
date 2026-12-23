// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who can see and read a Discord channel, by the order Discord applies its rules in.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::ids::Snowflake;
use crate::inbound_space::{Guild, Rule};
use crate::permissions::{ADMINISTRATOR, ALL, VIEW_CHANNEL};

pub const READ_MESSAGE_HISTORY: u64 = 1 << 16;
const READING: u64 = VIEW_CHANNEL | READ_MESSAGE_HISTORY;
/// What a rule allows and denies to let somebody see a channel, and to keep them out.
const IN: (u64, u64) = (VIEW_CHANNEL, 0);
const OUT: (u64, u64) = (0, VIEW_CHANNEL);

/// Who reads a channel on Discord, as far as a rule can tell people apart. Kept with a copied
/// channel, because what everybody may do in the whole server decides as well.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Readers {
    /// Whoever has no role.
    pub everyone: bool,
    /// Whoever has one of these, and none that is kept out.
    pub roles: Vec<Snowflake>,
    pub roles_kept_out: Vec<Snowflake>,
    /// Single people, whatever roles they have.
    pub people: Vec<Snowflake>,
    pub people_kept_out: Vec<Snowflake>,
}

/// Whom a change on Discord keeps from reading a channel.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Lost {
    pub everyone: bool,
    /// Whoever read it by having one of these.
    pub roles: Vec<Snowflake>,
    /// Whoever has one of these, whatever else they have.
    pub roles_kept_out: Vec<Snowflake>,
    /// Whoever read it whatever roles they have, and does not any more.
    pub people: Vec<Snowflake>,
    pub people_kept_out: Vec<Snowflake>,
}

impl Readers {
    /// Whom `now` keeps from reading who could before.
    pub fn lost_since(&self, now: &Self) -> Lost {
        let new = |now: &[Snowflake], before: &[Snowflake]| -> Vec<Snowflake> {
            let added = now.iter().filter(|id| !before.contains(id));
            added.copied().collect()
        };
        let unless = |open: bool, lost| if open { Vec::new() } else { lost };
        // An exception that is gone means nothing where everybody reads.
        let is_open = now.everyone && now.roles_kept_out.is_empty();
        Lost {
            everyone: self.everyone && !now.everyone,
            roles: unless(now.everyone, new(&self.roles, &now.roles)),
            roles_kept_out: new(&now.roles_kept_out, &self.roles_kept_out),
            people: unless(is_open, new(&self.people, &now.people)),
            people_kept_out: new(&now.people_kept_out, &self.people_kept_out),
        }
    }
}

/// What each role of a server may do before any channel says otherwise.
#[derive(Debug, Clone)]
pub struct Reach {
    guild: Snowflake,
    roles: HashMap<Snowflake, u64>,
}

impl Reach {
    /// The everyone role has the server's own number.
    pub fn of(guild: &Guild) -> Self {
        Self {
            guild: guild.id,
            roles: guild.roles.iter().map(|r| (r.id, r.permissions)).collect(),
        }
    }

    /// The rights of somebody with these roles in a channel with these rules.
    pub fn rights(&self, person: Option<Snowflake>, roles: &[Snowflake], rules: &[Rule]) -> u64 {
        let of = |role: &Snowflake| self.roles.get(role).copied().unwrap_or(0);
        let base = roles
            .iter()
            .fold(of(&self.guild), |all, role| all | of(role));
        if base & ADMINISTRATOR != 0 {
            return ALL;
        }
        let apply = |rights: u64, rules: &mut dyn Iterator<Item = &Rule>| {
            let (allow, deny) = rules.fold((0, 0), |(a, d), rule| (a | rule.allow, d | rule.deny));
            rights & !deny | allow
        };
        let everyone = |r: &&Rule| r.is_role && r.target == self.guild;
        let own = |r: &&Rule| r.is_role && r.target != self.guild && roles.contains(&r.target);
        let personal = |r: &&Rule| !r.is_role && Some(r.target) == person;
        let rights = apply(base, &mut rules.iter().filter(everyone));
        let rights = apply(rights, &mut rules.iter().filter(own));
        let rights = apply(rights, &mut rules.iter().filter(personal));
        if rights & VIEW_CHANNEL == 0 {
            return 0;
        }
        rights
    }

    fn reads(&self, person: Option<Snowflake>, roles: &[Snowflake], rules: &[Rule]) -> bool {
        self.rights(person, roles, rules) & READING == READING
    }

    fn is_administrator(&self, role: Snowflake) -> bool {
        self.roles
            .get(&role)
            .is_some_and(|rights| rights & ADMINISTRATOR != 0)
    }

    /// Who can both see a channel with these rules and read what was said there.
    pub fn readers(&self, rules: &[Rule]) -> Readers {
        let takes = |rule: &Rule| rule.deny & READING;
        let of_roles = || rules.iter().filter(|r| r.is_role && r.target != self.guild);
        let mut readers = Readers {
            everyone: self.reads(None, &[], rules),
            ..Readers::default()
        };
        let mut roles: Vec<_> = self.roles.keys().copied().collect();
        roles.sort_unstable();
        for role in roles.into_iter().filter(|role| *role != self.guild) {
            let is_out = of_roles().any(|rule| rule.target == role && takes(rule) != 0);
            if is_out && !self.is_administrator(role) {
                readers.roles_kept_out.push(role);
            } else if self.reads(None, &[role], rules) {
                readers.roles.push(role);
            }
        }
        for rule in rules.iter().filter(|rule| !rule.is_role) {
            // What their own rule does not give, any role of theirs can take away.
            let from_roles = READING & !rule.allow;
            if takes(rule) != 0 {
                readers.people_kept_out.push(rule.target);
            } else if self.reads(Some(rule.target), &[], rules)
                && of_roles().all(|other| takes(other) & from_roles == 0)
            {
                readers.people.push(rule.target);
            }
        }
        readers
    }

    /// The rules of a channel for a place where seeing one means reading all of it, and where
    /// other rights hold for the whole server: nobody reads it there who does not on Discord.
    pub fn rules_for_readers(&self, rules: &[Rule]) -> Vec<Rule> {
        let readers = self.readers(rules);
        let mut rules = rules.to_vec();
        let mut set = |is_role, target, (allow, deny)| {
            let at = rules
                .iter()
                .position(|r| (r.is_role, r.target) == (is_role, target));
            let at = at.unwrap_or_else(|| {
                rules.push(Rule {
                    is_role,
                    target,
                    allow: 0,
                    deny: 0,
                });
                rules.len() - 1
            });
            rules[at].allow = rules[at].allow & !VIEW_CHANNEL | allow;
            rules[at].deny = rules[at].deny & !VIEW_CHANNEL | deny;
        };
        if !readers.everyone {
            set(true, self.guild, OUT);
            let roles = readers.roles.iter();
            for role in roles.filter(|role| !self.is_administrator(**role)) {
                set(true, *role, IN);
            }
            for person in &readers.people {
                set(false, *person, IN);
            }
        }
        for role in &readers.roles_kept_out {
            set(true, *role, OUT);
        }
        for person in &readers.people_kept_out {
            set(false, *person, OUT);
        }
        // Seeing it without the history is not enough here.
        for rule in rules
            .iter_mut()
            .filter(|rule| rule.allow & VIEW_CHANNEL != 0)
        {
            let reads = match rule.is_role {
                true if rule.target == self.guild => readers.everyone,
                true => readers.everyone || readers.roles.contains(&rule.target),
                false => readers.people.contains(&rule.target),
            };
            if !reads {
                rule.allow &= !VIEW_CHANNEL;
            }
        }
        rules
    }

    /// Whether somebody sees the channel but not what was said before they opened it.
    pub fn hides_history(&self, rules: &[Rule]) -> bool {
        let hidden = |person, roles: &[Snowflake]| {
            self.rights(person, roles, rules) & READING == VIEW_CHANNEL
        };
        let all: Vec<Snowflake> = self.roles.keys().copied().collect();
        let takes = |rule: &&Rule| rule.is_role && rule.deny & READ_MESSAGE_HISTORY != 0;
        let people = || rules.iter().filter(|rule| !rule.is_role);
        hidden(None, &[])
            || all.iter().any(|role| hidden(None, &[*role]))
            // One role can open the channel and another take the history away.
            || rules
                .iter()
                .filter(takes)
                .any(|rule| all.iter().any(|role| hidden(None, &[rule.target, *role])))
            // A person can come in by a role and lose the history by their own rule.
            || people().any(|rule| {
                hidden(Some(rule.target), &[])
                    || all.iter().any(|role| hidden(Some(rule.target), &[*role]))
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const EVERYONE: Snowflake = Snowflake(1);
    const HELPER: Snowflake = Snowflake(2);
    const MUTED: Snowflake = Snowflake(3);
    const ADMIN: Snowflake = Snowflake(4);

    fn reach(everyone: u64) -> Reach {
        Reach {
            guild: EVERYONE,
            roles: [
                (EVERYONE, everyone),
                (HELPER, 0),
                (MUTED, 0),
                (ADMIN, ADMINISTRATOR),
            ]
            .into(),
        }
    }

    fn rule(target: Snowflake, allow: u64, deny: u64) -> Rule {
        Rule {
            is_role: true,
            target,
            allow,
            deny,
        }
    }

    #[test]
    fn a_role_is_heard_after_everyone_and_a_person_after_both() {
        let reach = reach(READING);
        let me = Snowflake(9);
        let mine = Rule {
            is_role: false,
            ..rule(me, READ_MESSAGE_HISTORY, 0)
        };
        let rules = [
            rule(EVERYONE, 0, READING),
            rule(HELPER, VIEW_CHANNEL, 0),
            mine,
        ];
        assert_eq!(reach.rights(None, &[], &rules), 0);
        assert_eq!(reach.rights(None, &[HELPER], &rules), VIEW_CHANNEL);
        assert_eq!(reach.rights(Some(me), &[HELPER], &rules), READING);
        assert_eq!(reach.rights(Some(me), &[], &rules), 0);
        assert_eq!(reach.rights(None, &[ADMIN], &rules), ALL);
    }

    #[test]
    fn history_is_hidden_only_from_somebody_who_sees_the_channel() {
        let open = reach(READING);
        assert!(!open.hides_history(&[]));
        assert!(reach(VIEW_CHANNEL).hides_history(&[]));
        assert!(open.hides_history(&[rule(EVERYONE, 0, READ_MESSAGE_HISTORY)]));
        assert!(!open.hides_history(&[rule(EVERYONE, 0, READING)]));
        let shut = |helper| [rule(EVERYONE, 0, READING), rule(HELPER, helper, 0)];
        assert!(!open.hides_history(&shut(READING)));
        assert!(open.hides_history(&shut(VIEW_CHANNEL)));
        // Opened by one role, taken away by another.
        let two = [
            rule(EVERYONE, 0, VIEW_CHANNEL),
            rule(HELPER, VIEW_CHANNEL, 0),
            rule(MUTED, 0, READ_MESSAGE_HISTORY),
        ];
        assert!(open.hides_history(&two));
    }

    #[test]
    fn only_a_loss_of_sight_closes_a_channel() {
        let open = reach(READING);
        let lost = |(before, old): (&Reach, &[Rule]), (now, new): (&Reach, &[Rule])| {
            before.readers(old).lost_since(&now.readers(new))
        };
        let closed = |before: &[Rule], now: &[Rule]| lost((&open, before), (&open, now));
        let nobody = Lost::default();
        let everybody = Lost {
            everyone: true,
            roles: vec![HELPER, MUTED],
            ..Lost::default()
        };
        assert_eq!(closed(&[], &[]), nobody);
        assert_eq!(closed(&[], &[rule(EVERYONE, 0, 1 << 11)]), nobody);
        for right in [VIEW_CHANNEL, READ_MESSAGE_HISTORY] {
            assert_eq!(closed(&[], &[rule(EVERYONE, 0, right)]), everybody);
            let muted = closed(&[], &[rule(MUTED, 0, right)]);
            assert_eq!(muted.roles_kept_out, [MUTED]);
            assert!(!muted.everyone);
        }
        assert_eq!(closed(&[rule(HELPER, 0, VIEW_CHANNEL)], &[]), nobody);
        let shut = rule(EVERYONE, 0, VIEW_CHANNEL);
        let opened = [shut, rule(HELPER, VIEW_CHANNEL, 0)];
        assert_eq!(closed(&opened, &[shut]).roles, [HELPER]);
        assert_eq!(closed(&opened, &[]), nobody);
        // No channel says a word about it when the whole server is closed.
        for rights in [VIEW_CHANNEL, READ_MESSAGE_HISTORY] {
            assert_eq!(lost((&open, &[]), (&reach(rights), &[])), everybody);
        }
    }

    #[test]
    fn somebody_with_a_role_can_lose_the_history_by_their_own_rule() {
        let mine = Rule {
            is_role: false,
            ..rule(Snowflake(9), 0, READ_MESSAGE_HISTORY)
        };
        let rules = [
            rule(EVERYONE, 0, VIEW_CHANNEL),
            rule(HELPER, READING, 0),
            mine,
        ];
        assert!(reach(READING).hides_history(&rules));
        assert!(!reach(READING).hides_history(&rules[..2]));
    }
}
