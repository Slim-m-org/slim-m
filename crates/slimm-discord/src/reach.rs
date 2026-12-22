// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who can see and read a Discord channel, by the order Discord applies its rules in.

use std::collections::HashMap;

use crate::ids::Snowflake;
use crate::inbound_space::{Guild, Rule};
use crate::permissions::{ADMINISTRATOR, ALL, VIEW_CHANNEL};

pub const READ_MESSAGE_HISTORY: u64 = 1 << 16;
const READING: u64 = VIEW_CHANNEL | READ_MESSAGE_HISTORY;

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

    /// Whether somebody sees the channel but not what was said before they opened it.
    pub fn hides_history(&self, rules: &[Rule]) -> bool {
        let hidden = |person, roles: &[Snowflake]| {
            self.rights(person, roles, rules) & READING == VIEW_CHANNEL
        };
        let all: Vec<Snowflake> = self.roles.keys().copied().collect();
        let takes = |rule: &&Rule| rule.is_role && rule.deny & READ_MESSAGE_HISTORY != 0;
        hidden(None, &[])
            || all.iter().any(|role| hidden(None, &[*role]))
            // One role can open the channel and another take the history away.
            || rules
                .iter()
                .filter(takes)
                .any(|rule| all.iter().any(|role| hidden(None, &[rule.target, *role])))
            || rules
                .iter()
                .filter(|rule| !rule.is_role)
                .any(|rule| hidden(Some(rule.target), &[]))
    }

    /// Whom a change of a channel's rules took sight or history from.
    pub fn closed_to(&self, before: &[Rule], now: &[Rule]) -> Vec<(bool, Snowflake)> {
        let of = |rules: &[Rule], (is_role, target)| {
            let known = rules
                .iter()
                .find(|r| (r.is_role, r.target) == (is_role, target));
            known.map_or((0, 0), |rule| (rule.allow & READING, rule.deny & READING))
        };
        let is_shut = self.rights(None, &[], now) & READING != READING;
        let mut targets: Vec<_> = before
            .iter()
            .chain(now)
            .map(|r| (r.is_role, r.target))
            .collect();
        targets.sort_unstable();
        targets.dedup();
        targets.retain(|target| {
            let ((allowed, denied), (allows, denies)) = (of(before, *target), of(now, *target));
            // Losing an exception means nothing in a channel that is open to everybody.
            denies & !denied != 0 || is_shut && allowed & !allows != 0
        });
        targets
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
        let reach = reach(READING);
        let closed = |before: &[Rule], now: &[Rule]| reach.closed_to(before, now);
        assert_eq!(closed(&[], &[]), []);
        assert_eq!(closed(&[], &[rule(EVERYONE, 0, 1 << 11)]), []);
        assert_eq!(
            closed(&[], &[rule(EVERYONE, 0, VIEW_CHANNEL)]),
            [(true, EVERYONE)]
        );
        assert_eq!(closed(&[rule(HELPER, 0, VIEW_CHANNEL)], &[]), []);
        let shut = rule(EVERYONE, 0, VIEW_CHANNEL);
        let opened = [shut, rule(HELPER, VIEW_CHANNEL, 0)];
        assert_eq!(closed(&opened, &[shut]), [(true, HELPER)]);
        assert_eq!(closed(&opened, &[]), []);
    }
}
