// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Many people asked about in one channel after another, whose roles are read only once.

use std::collections::{HashMap, HashSet};

use sqlx::Row;
use tokio::sync::OnceCell;
use uuid::Uuid;

use super::RoleContext;
use super::connector_cap::{CAP_COLUMN, TRIAL_COLUMN, effective_for};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::discord::rights::DiscordRight;
use crate::store::member_gate::MemberGate;
use crate::store::private_threads::narrowed;
use crate::store::thread_care::lock_deny;
use crate::store::timeouts::TIMEOUT_DENY;
use crate::store::{Channel, DM_CHANNEL_KIND, MAX_IDS_PER_QUERY, Store};

/// Reads what a channel asks for when it first asks: a DM never needs the roles.
pub struct Crowd<'a> {
    people: &'a [UserId],
    barred: OnceCell<Barred>,
    roles: OnceCell<Roles>,
}

/// What is taken from people wherever they are.
struct Barred {
    timed_out: HashMap<UserId, i64>,
    pending: HashSet<UserId>,
    rules_channel: Option<ChannelId>,
}

struct Roles {
    known: HashMap<Uuid, RoleContext>,
    /// For somebody the store does not know.
    unknown: RoleContext,
}

impl Barred {
    async fn load(store: &Store, people: &[UserId]) -> anyhow::Result<Self> {
        let timed_out = store.timed_out_among_until(people).await?;
        let pending = store.pending_among(people).await?;
        let rules_channel = match pending.is_empty() {
            true => None,
            false => store.join_gate().await?.rules_channel_id,
        };
        Ok(Self {
            timed_out,
            pending,
            rules_channel,
        })
    }

    fn deny(&self, user: UserId, channel: ChannelId) -> Permissions {
        let timeout = match self.timed_out.contains_key(&user) {
            true => TIMEOUT_DENY,
            false => Permissions::NONE,
        };
        let rules_channel = self.rules_channel;
        let gate = match self.pending.contains(&user) {
            true => MemberGate::Pending { rules_channel },
            false => MemberGate::Member,
        };
        timeout.union(gate.deny_in(Some(channel)))
    }
}

impl Roles {
    async fn load(store: &Store, people: &[UserId]) -> anyhow::Result<Self> {
        let (everyone_id, everyone_perms) = store.everyone_role().await?;
        let owner = store.space_owner().await?;
        let plain = || RoleContext {
            everyone_id,
            everyone_perms,
            ..RoleContext::none()
        };
        let mut known: HashMap<Uuid, RoleContext> = HashMap::new();
        for chunk in people.chunks(MAX_IDS_PER_QUERY) {
            // SQLite binds no arrays. Joined from `users`, so a webhook is recognised too.
            let mut builder = sqlx::QueryBuilder::new(format!(
                "SELECT u.id AS user_id, u.is_webhook AS is_webhook, {CAP_COLUMN} AS cap, {TRIAL_COLUMN} AS trial, \
                        r.id AS role_id, r.permissions AS permissions \
                 FROM users u \
                 LEFT JOIN member_roles mr ON mr.user_id = u.id \
                 LEFT JOIN roles r ON r.id = mr.role_id AND r.is_everyone = 0 \
                 WHERE u.id IN ("
            ));
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");
            for row in builder.build().fetch_all(&store.pool).await? {
                let user: Uuid = row.try_get("user_id")?;
                let context = known.entry(user).or_insert_with(|| RoleContext {
                    owner: owner == Some(UserId(user)),
                    ..plain()
                });
                context.cap = effective_for(
                    row.try_get::<Option<Permissions>, _>("cap")?,
                    row.try_get::<bool, _>("trial")?,
                );
                // A webhook holds no roles at all, `@everyone` included; see `load_roles`.
                if row.try_get::<i64, _>("is_webhook")? != 0 {
                    *context = RoleContext::webhook();
                    continue;
                }
                if let Some(role) = row.try_get::<Option<Uuid>, _>("role_id")? {
                    context.role_ids.push(role);
                    context.role_perms.push(row.try_get("permissions")?);
                }
            }
        }
        let unknown = plain();
        Ok(Self { known, unknown })
    }

    fn of(&self, user: UserId) -> &RoleContext {
        self.known.get(&user.0).unwrap_or(&self.unknown)
    }
}

impl<'a> Crowd<'a> {
    pub fn of(people: &'a [UserId]) -> Self {
        Self {
            people,
            barred: OnceCell::new(),
            roles: OnceCell::new(),
        }
    }

    /// Those `among` the crowd who hold all of `needed` in `channel_id`, in the order they came.
    pub async fn holders(
        &self,
        store: &Store,
        channel_id: ChannelId,
        among: &[UserId],
        needed: Permissions,
    ) -> anyhow::Result<Vec<UserId>> {
        if among.is_empty() {
            return Ok(Vec::new());
        }
        let Some(channel) = store.channel(channel_id).await? else {
            return Ok(Vec::new());
        };
        let is_private = channel.private_under.is_some();
        let locked = match is_private || channel.parent_message_id.is_some() {
            true => store.thread_is_locked(channel_id).await?,
            false => false,
        };
        // A thread has no overwrites of its own; see `permission_channel`.
        let Some(decides) = store.permission_channel(channel).await? else {
            return Ok(Vec::new());
        };
        let barred = Barred::load(store, self.people);
        let barred = self.barred.get_or_try_init(|| barred).await?;
        let left = |user, held: Permissions| held.remove(barred.deny(user, channel_id));
        if decides.kind == DM_CHANNEL_KIND {
            let mut holders = Vec::new();
            for (user, held) in in_dm(store, &decides, among).await? {
                if left(user, held).contains(needed) {
                    holders.push(user);
                }
            }
            return Ok(holders);
        }

        let roles = Roles::load(store, self.people);
        let roles = self.roles.get_or_try_init(|| roles).await?;
        let approved = match locked && !is_private {
            true => store.all_discord_rights().await?,
            false => Default::default(),
        };
        let overwrites = store.channel_overwrites(decides.id).await?;
        let members = match is_private {
            true => store.members_of_threads(&[channel_id]).await?,
            false => HashMap::new(),
        };
        let members = members.get(&channel_id);
        let mut holders = Vec::new();
        for &user in among {
            let context = roles.of(user);
            let keeps = approved.get(&user);
            let evaluated = match keeps {
                Some(rights) if rights.has(DiscordRight::ManageThreads) => RoleContext {
                    approved_for_threads: true,
                    ..context.clone()
                }
                .evaluate_for(user, &overwrites),
                _ => context.evaluate_for(user, &overwrites),
            };
            let locked = locked && (is_private || !evaluated.manages_threads);
            let mut held = evaluated.permissions;
            if is_private {
                held = narrowed(held, members.is_some_and(|all| all.contains(&user)));
            }
            if left(user, held.remove(lock_deny(held, locked))).contains(needed) {
                holders.push(user);
            }
        }
        Ok(holders)
    }
}

/// What the people of a DM hold there. Narrowed to them first, so it asks about eight at most.
async fn in_dm(
    store: &Store,
    dm: &Channel,
    among: &[UserId],
) -> anyhow::Result<Vec<(UserId, Permissions)>> {
    let Some(participants) = store.dm_participants(dm.id).await? else {
        return Ok(Vec::new());
    };
    let mut held = Vec::new();
    for &user in among.iter().filter(|user| participants.contains(user)) {
        held.push((user, store.dm_permissions(user, dm.id).await?));
    }
    Ok(held)
}
