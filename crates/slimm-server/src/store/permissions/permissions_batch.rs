// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The batched permission read paths: many candidates against one channel
//! (push fan-out), many channels against one caller (the rail listing and
//! `GET /channels`'s own bitmask), and many arbitrary channel ids against
//! one caller (the report queue's `channel_permissions` field).
//!
//! Split from `permissions.rs` when the batching pushed that file past the
//! 500-line ceiling. All three load a role context and a set of overwrites
//! with a bounded number of queries, then run the same pure
//! [`crate::permissions::evaluate`] the per-user path runs, and each carries
//! an equivalence test in `tests/it_spaces/permissions.rs` proving the answers
//! identical to asking the per-user path once per candidate.

use uuid::Uuid;

use super::super::Store;
use super::super::discord::rights::DiscordRight;
use super::super::member_gate::MemberGate;
use super::super::private_threads::narrowed;
use super::super::thread_care::lock_deny;
use super::super::timeouts::TIMEOUT_DENY;
use super::connector_cap::{CAP_COLUMN, TRIAL_COLUMN, effective_for};
use super::permissions_shared::judging;
use super::{ChannelOverwrite, RoleContext};
use crate::ids::{ChannelId, UserId};
use crate::permissions::{Permissions, evaluate, mask_unless_viewable};

impl Store {
    /// Which of `candidates` hold VIEW_CHANNEL in `channel_id`, answered with
    /// a bounded number of queries instead of a full evaluation per candidate.
    ///
    /// Push fan-out asked [`Self::has_permission`] once per push-registered
    /// user on every message, and each ask is its own channel fetch, two role
    /// queries and an overwrite fetch; on a busy channel that multiplied the
    /// per-message write-path work by the member count. This loads the
    /// channel, the @everyone role, every candidate's roles and the channel's
    /// overwrites once each, then runs the same pure [`evaluate`] per
    /// candidate, so the answers are identical by construction.
    ///
    /// A DM never reaches the evaluator, mirroring
    /// [`Self::permissions_in_channel`]. Its pair is fetched once here and the
    /// candidates are narrowed to it before anything else is asked, so the
    /// candidate count stops mattering on that branch too.
    ///
    /// It did not, until 2026-07-30. This doc comment and the one inside the
    /// branch both claimed the loop was bounded at two real checks while it ran
    /// `dm_permissions` - itself a `dm_channels` lookup plus up to two block
    /// lookups - once per candidate. The cost was negligible in practice, since
    /// the candidates are a self-host's push-registered users, which is exactly
    /// why nothing caught it; a comment stating a bound that is not there is
    /// worse than no comment, because the next reader believes it and looks
    /// somewhere else.
    pub async fn viewers_among(
        &self,
        channel_id: ChannelId,
        candidates: &[UserId],
    ) -> anyhow::Result<Vec<UserId>> {
        self.holders_among(channel_id, candidates, Permissions::VIEW_CHANNEL)
            .await
    }

    /// [`Store::viewers_among`] for any set of bits: the candidates who hold
    /// all of `needed` in `channel_id`.
    pub async fn holders_among(
        &self,
        channel_id: ChannelId,
        candidates: &[UserId],
        needed: Permissions,
    ) -> anyhow::Result<Vec<UserId>> {
        if candidates.is_empty() {
            return Ok(Vec::new());
        }
        let requested = channel_id;
        let Some(channel) = self.channel(channel_id).await? else {
            return Ok(Vec::new());
        };
        let is_private = channel.private_under.is_some();
        let locked = match is_private || channel.parent_message_id.is_some() {
            true => self.thread_is_locked(requested).await?,
            false => false,
        };
        // A thread has no overwrites of its own; see `permission_channel`.
        let Some(channel) = self.permission_channel(channel).await? else {
            return Ok(Vec::new());
        };
        let channel_id = channel.id;

        // One query: asking per candidate restores the cost this function removes.
        let timed_out = self.timed_out_among_until(candidates).await?;
        let pending = self.pending_among(candidates).await?;
        let rules_channel = match pending.is_empty() {
            true => None,
            false => self.join_gate().await?.rules_channel_id,
        };
        let deny_for = |user_id: UserId| {
            let timeout = match timed_out.contains_key(&user_id) {
                true => TIMEOUT_DENY,
                false => Permissions::NONE,
            };
            let gate = match pending.contains(&user_id) {
                true => MemberGate::Pending { rules_channel },
                false => MemberGate::Member,
            };
            timeout.union(gate.deny_in(Some(requested)))
        };

        if channel.kind == super::super::DM_CHANNEL_KIND {
            let Some(participants) = self.dm_participants(channel_id).await? else {
                return Ok(Vec::new());
            };
            let mut viewers = Vec::new();
            // Narrowed to the participants first, so this is at most eight checks.
            for &user_id in candidates {
                if !participants.contains(&user_id) {
                    continue;
                }
                if self
                    .dm_permissions(user_id, channel_id)
                    .await?
                    .remove(deny_for(user_id))
                    .contains(needed)
                {
                    viewers.push(user_id);
                }
            }
            return Ok(viewers);
        }

        let (everyone_id, everyone_perms) = self.everyone_role().await?;
        let owner = self.space_owner().await?;

        // One built query (no array binding in SQLite), joined from `users` so a webhook is recognised too.
        let mut role_rows = Vec::new();
        for chunk in candidates.chunks(crate::store::MAX_IDS_PER_QUERY) {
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
            role_rows.extend(builder.build().fetch_all(&self.pool).await?);
        }

        let approved = match locked && !is_private {
            true => self.all_discord_rights().await?,
            false => Default::default(),
        };
        let approved = |user: Uuid| {
            let rights = approved.get(&UserId(user));
            rights.is_some_and(|rights| rights.has(DiscordRight::ManageThreads))
        };

        use sqlx::Row;
        use std::collections::HashMap;
        let mut contexts: HashMap<Uuid, RoleContext> = HashMap::new();
        for row in role_rows {
            let user_id: Uuid = row.try_get("user_id")?;
            let context = contexts.entry(user_id).or_insert_with(|| RoleContext {
                everyone_id,
                everyone_perms,
                owner: owner == Some(UserId(user_id)),
                approved_for_threads: approved(user_id),
                ..RoleContext::none()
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
            if let Some(role_id) = row.try_get::<Option<Uuid>, _>("role_id")? {
                context.role_ids.push(role_id);
                context.role_perms.push(row.try_get("permissions")?);
            }
        }

        let overwrites = self.channel_overwrites(channel_id).await?;
        let unknown = RoleContext {
            everyone_id,
            everyone_perms,
            ..RoleContext::none()
        };
        let members = match is_private {
            true => self.members_of_threads(&[requested]).await?,
            false => HashMap::new(),
        };
        let members = members.get(&requested);
        let mut viewers = Vec::new();
        for &user_id in candidates {
            let context = contexts.get(&user_id.0).unwrap_or(&unknown);
            let evaluated = context.evaluate_for(user_id, &overwrites);
            let locked = locked && (is_private || !evaluated.manages_threads);
            let mut held = evaluated.permissions;
            if is_private {
                held = narrowed(held, members.is_some_and(|all| all.contains(&user_id)));
            }
            let perms = held
                .remove(lock_deny(held, locked))
                .remove(deny_for(user_id));
            if perms.contains(needed) {
                viewers.push(user_id);
            }
        }
        Ok(viewers)
    }

    /// The channels this user can view, in rail order.
    pub async fn visible_channels(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<super::super::Channel>> {
        self.channels_where(user_id, Permissions::VIEW_CHANNEL)
            .await
    }

    /// [`Self::visible_channels`], paired with each channel's own full
    /// effective bitmask - what `GET /channels`'s `permissions` field is
    /// populated from - and whether `@everyone` itself lacks VIEW_CHANNEL
    /// there, what that response's `restricted` field is populated from.
    /// Every row here already carries VIEW_CHANNEL by construction (this
    /// filters on exactly that bit, and every row came from
    /// [`Self::list_channels`] in the first place), so unlike the dedicated
    /// per-channel route and [`Self::permissions_in_channels`] below, there
    /// is no "channel does not exist" case a raw answer could be confused
    /// with, and nothing here needs [`crate::permissions::mask_unless_viewable`].
    pub async fn visible_channels_with_permissions(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<(super::super::Channel, Permissions, bool)>> {
        Ok(self
            .channel_permissions_all(user_id)
            .await?
            .into_iter()
            .filter(|(_, perms, _)| perms.contains(Permissions::VIEW_CHANNEL))
            .collect())
    }

    /// [`Store::list_channels`] filtered by `needed`, with the caller's role
    /// context loaded once. DMs and deleted channels are outside it, because
    /// they are outside `list_channels`.
    ///
    /// The rail handler used to ask [`Self::has_permission`] per channel, which
    /// re-fetched the channel row it already held and the same role context
    /// every iteration - 1 + 4C queries for C channels on a request every
    /// client fires at startup. This is four queries however many channels
    /// exist, evaluated by the same pure [`evaluate`]. The moderation queue
    /// asks the same question about MANAGE_MESSAGES, which is why the
    /// permission is a parameter rather than the VIEW_CHANNEL this started as.
    pub async fn channels_where(
        &self,
        user_id: UserId,
        needed: Permissions,
    ) -> anyhow::Result<Vec<super::super::Channel>> {
        Ok(self
            .channel_permissions_all(user_id)
            .await?
            .into_iter()
            .filter(|(_, perms, _)| perms.contains(needed))
            .map(|(channel, _, _)| channel)
            .collect())
    }

    /// The shared load-and-evaluate behind [`Self::channels_where`] and
    /// [`Self::visible_channels_with_permissions`]: every live channel's row
    /// paired with the caller's full effective bitmask in it and whether the
    /// channel is restricted, unfiltered. Both callers trim this to their own
    /// shape, so the query cost - one `load_roles` call and one batched
    /// overwrite fetch for however many channels exist - is paid once
    /// regardless of which is asked; this used to be `channels_where`'s own
    /// body before a second caller needed the bitmask itself rather than only
    /// a bool.
    ///
    /// "Restricted" is answered from the same per-channel `everyone_overwrite`
    /// this loop already isolates out of the shared overwrite fetch to build
    /// the caller's own bitmask, run back through [`evaluate`] with no roles
    /// and no member overwrite of any kind - `@everyone`'s own view of the
    /// channel, which is the same for every caller by construction. No new
    /// query and no new row: it is one extra CPU-only `evaluate` call per
    /// channel already being evaluated once for the caller's own bitmask.
    async fn channel_permissions_all(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<(super::super::Channel, Permissions, bool)>> {
        let channels = self.list_channels().await?;
        if channels.is_empty() {
            return Ok(Vec::new());
        }
        let roles = self.load_roles(user_id).await?;
        // Hoisted: the map closure below is synchronous and cannot await.
        let timeout_deny = self.timeout_deny(user_id).await?;
        let gate = self.member_gate(user_id).await?;

        self.evaluate_channels(channels, &roles, Some(user_id), |channel_id| {
            timeout_deny.union(gate.deny_in(Some(channel_id)))
        })
        .await
    }

    /// Evaluates `roles` in every one of `channels` with one batched overwrite fetch, removing
    /// `deny_in(channel)` from each answer; the body [`Self::channel_permissions_all`] and the role preview share.
    pub(super) async fn evaluate_channels(
        &self,
        channels: Vec<super::super::Channel>,
        roles: &RoleContext,
        member_id: Option<UserId>,
        deny_in: impl Fn(ChannelId) -> Permissions,
    ) -> anyhow::Result<Vec<(super::super::Channel, Permissions, bool)>> {
        let private = Self::private_among(&channels);
        let by_channel = self.overwrites_by_channel(judging(&channels)).await?;
        let private: Vec<ChannelId> = private.into_iter().map(|(id, _)| id).collect();
        let locked = self.locked_among(&private).await?;
        let own = match member_id {
            Some(user_id) => self.threads_of_member(&private, user_id).await?,
            None => Default::default(),
        };

        let empty = Vec::new();
        Ok(channels
            .into_iter()
            .map(|channel| {
                let judged_by = channel.private_under.unwrap_or(channel.id);
                let overwrites = by_channel.get(&judged_by.0).unwrap_or(&empty);
                let evaluated = roles.evaluate_as(member_id, overwrites);
                let mut perms = evaluated.permissions;
                if channel.private_under.is_some() {
                    perms = narrowed(perms, own.contains(&channel.id));
                    perms = perms.remove(lock_deny(perms, locked.contains(&channel.id)));
                }
                let perms = perms.remove(deny_in(channel.id));
                let everyone_sees = channel.private_under.is_none();
                let restricted = !everyone_sees
                    || !evaluate(
                        roles.everyone_perms,
                        &[],
                        evaluated.everyone_overwrite,
                        &[],
                        None,
                    )
                    .contains(Permissions::VIEW_CHANNEL);
                (channel, perms, restricted)
            })
            .collect())
    }

    /// Every overwrite on `channel_ids`, grouped by channel, in one built query (no array
    /// binding in SQLite) for as many as one can take.
    pub(super) async fn overwrites_by_channel(
        &self,
        channel_ids: impl Iterator<Item = ChannelId>,
    ) -> anyhow::Result<std::collections::HashMap<Uuid, Vec<ChannelOverwrite>>> {
        use sqlx::Row;
        let mut by_channel: std::collections::HashMap<Uuid, Vec<ChannelOverwrite>> =
            std::collections::HashMap::new();
        // Distinct, or the rows of one named in two chunks would be there twice.
        let ids: std::collections::HashSet<ChannelId> = channel_ids.collect();
        let ids: Vec<ChannelId> = ids.into_iter().collect();
        for chunk in ids.chunks(crate::store::MAX_IDS_PER_QUERY) {
            let mut builder = sqlx::QueryBuilder::new(
                "SELECT channel_id, target_type, target_id, allow, deny \
                 FROM channel_overwrites WHERE channel_id IN (",
            );
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");
            for row in builder.build().fetch_all(&self.pool).await? {
                by_channel
                    .entry(row.try_get("channel_id")?)
                    .or_default()
                    .push(ChannelOverwrite {
                        target_type: row.try_get("target_type")?,
                        target_id: row.try_get("target_id")?,
                        allow: row.try_get("allow")?,
                        deny: row.try_get("deny")?,
                    });
            }
        }
        Ok(by_channel)
    }

    /// The caller's effective permissions in each of `channel_ids`, batched
    /// so a report page costs one shared query rather than one
    /// [`Self::permissions_in_channel`] call per report.
    ///
    /// Unlike [`Self::channels_where`], this does not start from
    /// [`Self::list_channels`] - it answers for exactly the ids it is asked
    /// about, which is what lets it reach a DM or a deleted channel:
    /// `list_channels` excludes both by construction (see
    /// docs/decisions/0005-threads.md), and those are precisely the two
    /// report cases docs/decisions/0011-per-channel-permissions.md names as
    /// needing this. Each id resolves independently: a thread through
    /// [`Self::permission_channel`], a DM through [`Self::dm_permissions`], a
    /// dead or nonexistent id to [`Permissions::NONE`], and everything else
    /// through the ordinary evaluator - sharing one [`Self::load_roles`] call
    /// and one `IN`-batched overwrite fetch across however many ordinary
    /// channels the page names. Masked with
    /// [`crate::permissions::mask_unless_viewable`], the same guard
    /// `http::channel_permissions` applies to its own answer and for the
    /// identical existence-probe reason.
    ///
    /// Query cost is bounded independently of how long the id list is, which
    /// matters because `may_link` hands this every channel that has ever
    /// attached one sha256 - a widely forwarded image, on the message-send
    /// path. Per call: one `timeout_deny`, one `load_roles`, at most three
    /// rounds in [`Self::resolve_permission_channels`], one
    /// [`Self::dm_permissions_batch`] (a pair query plus two block reads) if
    /// any id is a DM, and one
    /// batched overwrite query for the rest. It was a `channel` fetch per
    /// distinct id plus a `dm_permissions` call per distinct DM until this was
    /// batched; the doc comment recording that cost is what made it findable.
    pub async fn permissions_in_channels(
        &self,
        user_id: UserId,
        channel_ids: &[ChannelId],
    ) -> anyhow::Result<std::collections::HashMap<ChannelId, Permissions>> {
        use std::collections::HashMap;

        let mut result: HashMap<ChannelId, Permissions> = HashMap::new();
        if channel_ids.is_empty() {
            return Ok(result);
        }

        let timeout_deny = self.timeout_deny(user_id).await?;
        let gate = self.member_gate(user_id).await?;
        let mut roles = self.load_roles(user_id).await?;

        let resolved = self.resolve_permission_channels(channel_ids).await?;
        for channel_id in resolved.dead {
            result.insert(channel_id, Permissions::NONE);
        }
        if !resolved.dms.is_empty() {
            let mut dm_ids: Vec<ChannelId> = resolved.dms.iter().map(|(_, dm)| *dm).collect();
            dm_ids.sort();
            dm_ids.dedup();
            let dm_permissions = self.dm_permissions_batch(user_id, &dm_ids).await?;
            for (requested_id, dm_id) in resolved.dms {
                let permissions = dm_permissions
                    .get(&dm_id)
                    .copied()
                    .unwrap_or(Permissions::NONE)
                    .remove(timeout_deny)
                    .remove(gate.deny_in(Some(requested_id)));
                result.insert(requested_id, mask_unless_viewable(permissions));
            }
        }

        let ordinary = resolved.ordinary;
        if ordinary.is_empty() {
            return Ok(result);
        }

        // Deduplicated, since several requested ids can resolve to one channel.
        let mut resolved_ids: Vec<ChannelId> = ordinary.iter().map(|(_, c)| c.id).collect();
        resolved_ids.sort_by_key(|id| id.0);
        resolved_ids.dedup();
        let by_channel = self.overwrites_by_channel(resolved_ids.into_iter()).await?;

        let threads = ordinary.iter().filter(|(id, channel)| *id != channel.id);
        let threads: Vec<ChannelId> = threads.map(|(id, _)| *id).collect();
        let locked = self.locked_among(&threads).await?;
        if !locked.is_empty() {
            self.approve_for_threads(&mut roles, user_id).await?;
        }
        let own = self.threads_of_member(&resolved.private, user_id).await?;

        let empty = Vec::new();
        for (requested_id, channel) in ordinary {
            let overwrites = by_channel.get(&channel.id.0).unwrap_or(&empty);
            let evaluated = roles.evaluate_for(user_id, overwrites);
            let is_private = resolved.private.contains(&requested_id);
            let is_locked = locked.contains(&requested_id);
            let mut held = evaluated.permissions;
            if is_private {
                held = narrowed(held, own.contains(&requested_id));
            }
            let is_shut = is_locked && (is_private || !evaluated.manages_threads);
            let perms = held
                .remove(lock_deny(held, is_shut))
                .remove(timeout_deny)
                .remove(gate.deny_in(Some(requested_id)));
            result.insert(requested_id, mask_unless_viewable(perms));
        }

        Ok(result)
    }
}
