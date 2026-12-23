// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every combination of what decides who reads a channel, there and here: what everyone and
//! two roles may do in the whole server, what a channel says about each and about one person,
//! and what everyone may do in this Space. Nobody ever reads more here.

use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::{Guild, Rule};
use slimm_discord::permissions::{VIEW_CHANNEL, to_slim};
use slimm_discord::reach::{READ_MESSAGE_HISTORY, Reach};
use uuid::Uuid;

use super::{Here, LostRoles, VIEW};
use crate::permissions::{Overwrite, Permissions, evaluate};

const EVERYONE: Snowflake = Snowflake(1);
const ROLES: [Snowflake; 2] = [Snowflake(2), Snowflake(3)];
const PERSON: Snowflake = Snowflake(9);
const READING: u64 = VIEW_CHANNEL | READ_MESSAGE_HISTORY;
/// Which of the two roles somebody has.
const HELD: [&[usize]; 4] = [&[], &[0], &[1], &[0, 1]];

/// One Discord server with one channel, picked by a number.
#[derive(Debug, Clone)]
struct There {
    rights: [u64; 3],
    rules: Vec<Rule>,
}

/// 4 kinds of rights for each of three, 9 rules for each of four.
const ALL: usize = 4 * 4 * 4 * 9 * 9 * 9 * 9;
/// Shares no factor with any of them, so every pair of them is still met. One is every case.
const EVERY: usize = 7;

impl There {
    fn number(mut n: usize) -> Self {
        let mut pick = |of: usize| {
            let picked = n % of;
            n /= of;
            picked
        };
        let rights = [0; 3].map(|_| [0, VIEW_CHANNEL, READ_MESSAGE_HISTORY, READING][pick(4)]);
        let targets = [
            (true, EVERYONE),
            (true, ROLES[0]),
            (true, ROLES[1]),
            (false, PERSON),
        ];
        let rules = targets.map(|(is_role, target)| {
            let (mut allow, mut deny) = (0, 0);
            for right in [VIEW_CHANNEL, READ_MESSAGE_HISTORY] {
                match pick(3) {
                    0 => {}
                    1 => allow |= right,
                    _ => deny |= right,
                }
            }
            Rule {
                is_role,
                target,
                allow,
                deny,
            }
        });
        let rules = rules.into_iter().filter(|rule| rule.allow | rule.deny != 0);
        Self {
            rights,
            rules: rules.collect(),
        }
    }

    fn reach(&self) -> Reach {
        let role = |id: Snowflake, rights: u64| serde_json::json!({ "id": id, "permissions": rights.to_string() });
        let roles = [EVERYONE, ROLES[0], ROLES[1]];
        let roles: Vec<_> = roles
            .iter()
            .zip(self.rights)
            .map(|(id, r)| role(*id, r))
            .collect();
        let guild = serde_json::json!({ "id": EVERYONE, "name": "x", "roles": roles });
        Reach::of(&Guild::read(&guild).unwrap())
    }

    fn reads(&self, reach: &Reach, is_person: bool, held: &[usize]) -> bool {
        let held: Vec<_> = held.iter().map(|n| ROLES[*n]).collect();
        let person = is_person.then_some(PERSON);
        reach.rights(person, &held, &self.rules) & READING == READING
    }

    /// The channel as a copy makes it in a Space whose everyone has these rights.
    fn copied(&self, reach: &Reach, everyone: Permissions) -> Copy {
        let rules = reach.rules_for_readers(&self.rules);
        let of = |is_role, target| {
            let rule = rules
                .iter()
                .find(|r| (r.is_role, r.target) == (is_role, target));
            rule.map(|rule| Overwrite {
                allow: Permissions::from_bits(to_slim(rule.allow, 0)),
                deny: Permissions::from_bits(to_slim(rule.deny, 0)),
            })
        };
        let rights = |n: usize| Permissions::from_bits(to_slim(self.rights[n], 0));
        let ids = [EVERYONE, ROLES[0], ROLES[1]].map(uuid);
        let rules_of_roles = [EVERYONE, ROLES[0], ROLES[1]].into_iter();
        Copy {
            person: of(false, PERSON),
            here: Here {
                everyone: ids[0],
                roles: ids
                    .into_iter()
                    .zip([everyone, rights(1), rights(2)])
                    .collect(),
                rules: rules_of_roles
                    .filter_map(|id| Some((uuid(id), of(true, id)?)))
                    .collect(),
                lets_a_person_in: of(false, PERSON).is_some_and(|rule| rule.allow.contains(VIEW)),
            },
        }
    }
}

struct Copy {
    here: Here,
    person: Option<Overwrite>,
}

impl Copy {
    fn sees(&self, is_person: bool, held: &[usize]) -> bool {
        let held: Vec<Uuid> = held.iter().map(|n| uuid(ROLES[*n])).collect();
        let rights: Vec<_> = held.iter().map(|id| self.here.roles[id]).collect();
        let rules: Vec<_> = held
            .iter()
            .filter_map(|id| self.here.rules.get(id).copied())
            .collect();
        let everyone = self.here.everyone;
        let of_everyone = self.here.rules.get(&everyone).copied();
        let person = self.person.filter(|_| is_person);
        evaluate(
            self.here.roles[&everyone],
            &rights,
            of_everyone,
            &rules,
            person,
        )
        .contains(VIEW)
    }
}

fn uuid(id: Snowflake) -> Uuid {
    Uuid::from_u128(u128::from(id.0))
}

fn everybody() -> impl Iterator<Item = (bool, &'static [usize])> {
    let one = |is_person| HELD.into_iter().map(move |held| (is_person, held));
    one(false).chain(one(true))
}

#[test]
fn nobody_reads_a_copied_channel_who_does_not_on_discord() {
    let (mut fewer, mut same) = (0, 0);
    for n in (0..ALL).step_by(EVERY) {
        let there = There::number(n);
        let reach = there.reach();
        for everyone in [Permissions::NONE, VIEW] {
            let copy = there.copied(&reach, everyone);
            for (is_person, held) in everybody() {
                let (reads, sees) = (
                    there.reads(&reach, is_person, held),
                    copy.sees(is_person, held),
                );
                assert!(reads || !sees, "{there:?}, {held:?}, person: {is_person}");
                if everyone == Permissions::NONE {
                    continue;
                }
                // Strict is easy: with one role or none, nobody may be kept out for nothing.
                if !is_person && held.len() < 2 {
                    assert_eq!(reads, sees, "{there:?}, {held:?}");
                }
                if reads != sees {
                    fewer += 1;
                } else {
                    same += 1;
                }
            }
        }
    }
    assert!(
        fewer * 10 < same,
        "{fewer} are kept out for nothing, {same} are right"
    );
}

/// Numbers that jump about, the same ones every time.
fn jump(n: &mut u64) -> usize {
    *n = n
        .wrapping_mul(6_364_136_223_846_793_005)
        .wrapping_add(1_442_695_040_888_963_407);
    (*n >> 33) as usize % ALL
}

#[test]
fn a_channel_that_is_stricter_on_discord_since_is_noticed() {
    let mut n = 1;
    let mut noticed = 0;
    for _ in 0..60_000 {
        let (before, now) = (There::number(jump(&mut n)), There::number(jump(&mut n)));
        let reaches = (before.reach(), now.reach());
        let copy = before.copied(&reaches.0, VIEW);
        let readers = reaches.0.readers(&before.rules);
        let lost = readers.lost_since(&reaches.1.readers(&now.rules));
        let ids = |list: &[Snowflake]| list.iter().copied().map(uuid).collect::<Vec<_>>();
        let mut roles = ids(&lost.roles);
        roles.extend(lost.everyone.then_some(uuid(EVERYONE)));
        let kept_out = ids(&lost.roles_kept_out);
        let is_closed = copy.here.is_open_to_any(&LostRoles { roles, kept_out });
        noticed += usize::from(is_closed);
        for (is_person, held) in everybody() {
            // A single person is looked at with the rule and the roles they have here.
            let is_let_in = copy.here.lets_a_person_in && lost.people == [PERSON];
            let is_known = is_person && (is_let_in || lost.people_kept_out == [PERSON]);
            let leaks = copy.sees(is_person, held) && !now.reads(&reaches.1, is_person, held);
            assert!(
                !leaks || is_closed || is_known,
                "{before:?}\n{now:?}, {held:?}, person: {is_person}"
            );
        }
    }
    assert!(noticed > 1_000);
}
