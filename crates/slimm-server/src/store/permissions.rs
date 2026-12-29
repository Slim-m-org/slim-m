// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Role and overwrite persistence, and the effective-permission read path.
//!
//! The pure precedence logic lives in [`crate::permissions`]; this module loads
//! a user's roles and a channel's overwrites and feeds them to the evaluator.

use uuid::Uuid;

use super::Store;
use super::private_threads::narrowed;
use super::thread_care::lock_deny;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::{Overwrite, Permissions, evaluate};
use crate::store::Turn;

pub(super) mod channel_overwrites;
pub(super) mod connector_cap;
pub(super) mod crowd;
pub(super) mod permissions_batch;
pub(super) mod permissions_preview;
pub(super) mod permissions_resolve;
mod permissions_shared;

pub use channel_overwrites::{ChannelOverwrite, OverwritePair};
pub(super) use channel_overwrites::{everyone_role_id, overwrite_pair, set_overwrite};
pub use crowd::Crowd;
pub use permissions_shared::SharedOverwrites;

/// A user's roles, resolved once and reused by every permission read path.
#[derive(Clone)]
pub(super) struct RoleContext {
    pub(super) everyone_id: Option<Uuid>,
    pub(super) everyone_perms: Permissions,
    pub(super) role_perms: Vec<Permissions>,
    pub(super) role_ids: Vec<Uuid>,
    /// The Space owner holds every permission whatever their roles and any overwrite say.
    pub(super) owner: bool,
    /// The most this principal may hold, whatever its roles say; see `connector_cap`.
    pub(super) cap: Permissions,
    /// A webhook's principal holds nothing, whatever an overwrite names it in (decision 0030).
    pub(super) webhook: bool,
    /// A bot approved for Discord's Manage Threads. Read only where it matters, by
    /// [`Store::approve_for_threads`].
    pub(super) approved_for_threads: bool,
}

impl RoleContext {
    /// The context of a principal that holds nothing, not even `@everyone`.
    pub(super) fn none() -> Self {
        Self {
            everyone_id: None,
            everyone_perms: Permissions::NONE,
            role_perms: Vec::new(),
            role_ids: Vec::new(),
            owner: false,
            cap: Permissions::ALL,
            webhook: false,
            approved_for_threads: false,
        }
    }

    /// The context of a webhook's principal.
    pub(super) fn webhook() -> Self {
        Self {
            webhook: true,
            ..Self::none()
        }
    }

    /// What `@everyone` and the roles grant together, under the cap, so a role's ADMINISTRATOR
    /// bypasses overwrites only for a principal whose cap holds it.
    fn granted(&self) -> Permissions {
        let granted = self
            .role_perms
            .iter()
            .fold(self.everyone_perms, |held, role| held.union(*role));
        match self.cap.contains(Permissions::ADMINISTRATOR) {
            true => granted,
            false => granted.intersect(self.cap),
        }
    }

    /// The deployment-level grant, before any timeout or join gate is subtracted.
    pub(super) fn base(&self) -> Permissions {
        if self.owner {
            return self.cap;
        }
        if self.webhook {
            return Permissions::NONE;
        }
        evaluate(self.granted(), &[], None, &[], None).intersect(self.cap)
    }

    /// Sorts `overwrites` into the tiers `user_id` is subject to and runs the
    /// pure evaluator, so every read path buckets overwrites the same way.
    pub(super) fn evaluate_for(
        &self,
        user_id: UserId,
        overwrites: &[ChannelOverwrite],
    ) -> Evaluated {
        self.evaluate_as(Some(user_id), overwrites)
    }

    /// [`Self::evaluate_for`] for a principal that may hold no member overwrite at all, as a role preview does.
    pub(super) fn evaluate_as(
        &self,
        member_id: Option<UserId>,
        overwrites: &[ChannelOverwrite],
    ) -> Evaluated {
        let mut everyone = None;
        let mut roles = Vec::new();
        let mut member = None;
        let mut is_denied = false;
        for row in overwrites {
            let overwrite = Overwrite {
                allow: row.allow,
                deny: row.deny,
            };
            match row.target_type.as_str() {
                "role" if Some(row.target_id) == self.everyone_id => everyone = Some(overwrite),
                "role" if self.role_ids.contains(&row.target_id) => roles.push(overwrite),
                "member" if Some(UserId(row.target_id)) == member_id => member = Some(overwrite),
                _ => continue,
            }
            is_denied |= row.deny.contains(Permissions::MANAGE_CHANNELS);
        }
        let permissions = match (self.owner, self.webhook) {
            (true, _) => Permissions::ALL,
            (false, true) => Permissions::NONE,
            (false, false) => evaluate(self.granted(), &[], everyone, &roles, member),
        };
        let permissions = permissions.intersect(self.cap);
        Evaluated {
            permissions,
            manages_threads: permissions.contains(Permissions::MANAGE_CHANNELS)
                || self.approved_for_threads && !is_denied,
            everyone_overwrite: everyone,
        }
    }
}

/// What [`RoleContext::evaluate_for`] decided, plus the `@everyone` tier it
/// isolated on the way, which `restricted` is answered from.
pub(super) struct Evaluated {
    pub(super) permissions: Permissions,
    /// Whether they manage the public threads there: with Manage Channels, or as a bot approved
    /// for it whom no overwrite denies Manage Channels.
    pub(super) manages_threads: bool,
    pub(super) everyone_overwrite: Option<Overwrite>,
}

impl Store {
    /// Grants a role to a member. Idempotent, and never stores `@everyone`, which everyone holds.
    pub async fn assign_role(&self, user_id: UserId, role_id: RoleId) -> anyhow::Result<bool> {
        let turn = self.turn().await?;
        self.assign_role_in(turn, user_id, role_id).await
    }

    /// Records that a person, not a bot or an invite, gave this member the role.
    pub async fn mark_role_given_by_hand(
        &self,
        user_id: UserId,
        role_id: RoleId,
        giver: UserId,
    ) -> anyhow::Result<bool> {
        let marked = sqlx::query(
            "UPDATE member_roles SET given_by_hand = 1 \
             WHERE user_id = ?1 AND role_id = ?2 AND given_by_hand = 0 \
               AND EXISTS (SELECT 1 FROM users WHERE id = ?3 AND is_bot = 0 AND is_webhook = 0)",
        )
        .bind(user_id)
        .bind(role_id)
        .bind(giver)
        .execute(&self.writer)
        .await?;
        Ok(marked.rows_affected() > 0)
    }

    /// [`Self::assign_role`] in a turn the caller judged under.
    pub async fn assign_role_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
        role_id: RoleId,
    ) -> anyhow::Result<bool> {
        let inserted = sqlx::query!(
            "INSERT OR IGNORE INTO member_roles (user_id, role_id)
             SELECT ?, id FROM roles WHERE id = ? AND is_everyone = 0",
            user_id,
            role_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        tx.commit().await?;
        Ok(inserted > 0)
    }

    /// Clears a channel's role overwrite. Idempotent: clearing one that is
    /// not set still succeeds, the same as removing a reaction that is not
    /// there does.
    pub async fn delete_role_overwrite(
        &self,
        channel_id: ChannelId,
        role_id: RoleId,
    ) -> anyhow::Result<Option<OverwritePair>> {
        self.delete_overwrite(channel_id, "role", role_id.0).await
    }

    /// Clears a channel's member overwrite. Idempotent, the same way.
    pub async fn delete_member_overwrite(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
    ) -> anyhow::Result<Option<OverwritePair>> {
        self.delete_overwrite(channel_id, "member", user_id.0).await
    }

    async fn delete_overwrite(
        &self,
        channel_id: ChannelId,
        target_type: &str,
        target_id: Uuid,
    ) -> anyhow::Result<Option<OverwritePair>> {
        let mut tx = self.begin_write().await?;
        let was = overwrite_pair(&mut tx, channel_id, target_type, target_id).await?;
        sqlx::query!(
            "DELETE FROM channel_overwrites
             WHERE channel_id = ? AND target_type = ? AND target_id = ?",
            channel_id,
            target_type,
            target_id
        )
        .execute(&mut *tx)
        .await?;
        super::category_overwrites::mark_unsynced(&mut *tx, channel_id).await?;
        super::voice_rooms::copy_lobby_overwrites_into_rooms(&mut tx, channel_id).await?;
        tx.commit().await?;
        Ok(was)
    }

    /// The user's guild-level permissions, ignoring any channel. Applies the
    /// `@everyone` base, the role union, and the owner and administrator
    /// bypasses, then subtracts any timeout in force and the join gate.
    pub async fn base_permissions(&self, user_id: UserId) -> anyhow::Result<Permissions> {
        Ok(self
            .granted_base_permissions(user_id)
            .await?
            .remove(self.member_deny(user_id, None).await?))
    }

    /// [`Self::base_permissions`] before the timeout subtraction: what this
    /// member's roles grant them, which is what a moderation check has to
    /// compare against so that timing somebody out cannot itself be what
    /// makes them look junior enough to time out again.
    pub async fn granted_base_permissions(&self, user_id: UserId) -> anyhow::Result<Permissions> {
        Ok(self.load_roles(user_id).await?.base())
    }

    /// The user's effective permissions in a specific channel, applying the base
    /// then the channel overwrites in precedence order.
    ///
    /// A channel that does not exist grants nothing. Without that, a probe for
    /// a fabricated channel id would inherit the base `@everyone` permissions
    /// (it has no overwrites) and be distinguishable from a real channel the
    /// caller may not view, which would leak channel existence.
    ///
    /// A direct-message channel does not run through the role and overwrite
    /// model at all: see [`Store::dm_permissions`] for why, and specifically
    /// why that has to hold even against ADMINISTRATOR, which the evaluator
    /// bypasses for every other channel on purpose.
    pub async fn permissions_in_channel(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<Permissions> {
        Ok(self
            .granted_in_channel(user_id, channel_id)
            .await?
            .remove(self.member_deny(user_id, Some(channel_id)).await?))
    }

    /// [`Self::permissions_in_channel`] before the timeout subtraction, for a
    /// caller that needs the unmasked grant itself - the per-channel sibling
    /// of [`Self::granted_base_permissions`], and for the same reason: an
    /// actor-versus-target escalation check has to compare what a target's
    /// roles and overwrites grant them, not what a timeout already in force
    /// has left them with.
    pub async fn granted_permissions_in_channel(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<Permissions> {
        self.granted_in_channel(user_id, channel_id).await
    }

    /// [`Self::permissions_in_channel`] before the timeout subtraction.
    ///
    /// Split out rather than masking inline so that both the role path and
    /// the direct-message early return are covered by construction: a mask
    /// written after the `evaluate` call would have silently spared DMs,
    /// which is the one channel kind where being timed out matters most to
    /// get right, since nobody else is there to notice it did not apply.
    async fn granted_in_channel(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<Permissions> {
        // A nonexistent channel grants nothing; see the note on this function.
        let Some(channel) = self.channel(channel_id).await? else {
            return Ok(Permissions::NONE);
        };
        self.evaluate_channel_permissions(user_id, channel).await
    }

    /// Whether `user_id` held VIEW_CHANNEL in `channel_id` immediately before
    /// it was soft-deleted. [`Self::channel`] excludes a deleted row, so the
    /// ordinary check always answers "no channel" once this fires; a delete
    /// leaves roles and overwrites untouched, so evaluating them against the
    /// pre-delete row is exact, not a snapshot. A DM answers from its pair,
    /// and `http::channels::delete` refuses to delete one either way. The
    /// timeout and the join gate are subtracted, as for a live channel.
    pub async fn viewed_channel_before_delete(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<bool> {
        let Some(channel) = self.channel_including_deleted(channel_id).await? else {
            return Ok(false);
        };
        let deny = self.member_deny(user_id, Some(channel_id)).await?;
        Ok(self
            .evaluate_channel_permissions(user_id, channel)
            .await?
            .remove(deny)
            .contains(Permissions::VIEW_CHANNEL))
    }

    /// Resolves the channel a permission check against `channel` should
    /// actually run: itself, unless `channel` is a thread, in which case its
    /// overwrites and kind are never consulted at all - it delegates
    /// entirely to the channel its parent message lives in, "a thread
    /// inherits the parent channel's permissions" per
    /// docs/decisions/0005-threads.md. `None` means that parent no longer
    /// resolves to a live channel, so the caller should deny rather than fall
    /// back to the thread's own (nonexistent) overwrite bucket.
    ///
    /// A private thread is judged by the channel it is under, then [`narrowed`] to its members.
    /// That channel is taken deleted or not: a trigger deletes the two together, and who saw a
    /// thread just deleted has to be told.
    pub(super) async fn permission_channel(
        &self,
        channel: super::Channel,
    ) -> anyhow::Result<Option<super::Channel>> {
        if let Some(under) = channel.private_under {
            return self.channel_including_deleted(under).await;
        }
        let Some(parent_message_id) = channel.parent_message_id else {
            return Ok(Some(channel));
        };
        let parent_channel_id = sqlx::query_scalar!(
            r#"SELECT channel_id AS "channel_id!: ChannelId" FROM messages WHERE id = ?"#,
            parent_message_id
        )
        .fetch_optional(&self.pool)
        .await?;
        match parent_channel_id {
            // No thread is ever opened in a private one; if there were, its rows would let all in.
            Some(parent_channel_id) => Ok(self
                .channel(parent_channel_id)
                .await?
                .filter(|parent| parent.private_under.is_none())),
            None => Ok(None),
        }
    }

    /// The shared body of [`Self::granted_in_channel`] and
    /// [`Self::viewed_channel_before_delete`] once a channel row is already in
    /// hand, whether or not it is still live, so the overwrite-precedence
    /// bucketing exists once here rather than a fourth copy alongside the two
    /// `tests/it_spaces/permissions.rs` already tracks in `permissions_batch.rs`.
    async fn evaluate_channel_permissions(
        &self,
        user_id: UserId,
        channel: super::Channel,
    ) -> anyhow::Result<Permissions> {
        let (thread, is_private) = (channel.id, channel.private_under.is_some());
        let locked = match is_private || channel.parent_message_id.is_some() {
            true => self.thread_is_locked(thread).await?,
            false => false,
        };
        // A thread never has overwrites of its own; see `permission_channel`.
        let Some(channel) = self.permission_channel(channel).await? else {
            return Ok(Permissions::NONE);
        };
        let channel_id = channel.id;
        // DMs skip the role and overwrite model; see `granted_in_channel`'s note.
        if channel.kind == super::DM_CHANNEL_KIND {
            return self.dm_permissions(user_id, channel_id).await;
        }

        let mut roles = self.load_roles(user_id).await?;
        if locked && !is_private {
            self.approve_for_threads(&mut roles, user_id).await?;
        }
        let overwrites = self.channel_overwrites(channel_id).await?;
        let evaluated = roles.evaluate_for(user_id, &overwrites);
        let locked = locked && (is_private || !evaluated.manages_threads);
        let mut held = evaluated.permissions;
        if is_private {
            let is_member = self.threads_of_member(&[thread], user_id).await?;
            held = narrowed(held, is_member.contains(&thread));
        }
        Ok(held.remove(lock_deny(held, locked)))
    }

    /// What `user_id` would hold in a channel synced with `category`: its
    /// rows over their roles, less a timeout or the join gate. The ceiling
    /// for editing the category, as a channel's permissions are for its own rows.
    pub async fn permissions_in_category(
        &self,
        user_id: UserId,
        category: crate::ids::ChannelCategoryId,
    ) -> anyhow::Result<Permissions> {
        let roles = self.load_roles(user_id).await?;
        let overwrites = self.category_overwrites(category).await?;
        Ok(roles
            .evaluate_for(user_id, &overwrites)
            .permissions
            .remove(self.member_deny(user_id, None).await?))
    }

    /// Whether the user holds every bit in `needed` in this channel.
    pub async fn has_permission(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        needed: Permissions,
    ) -> anyhow::Result<bool> {
        Ok(self
            .permissions_in_channel(user_id, channel_id)
            .await?
            .contains(needed))
    }

    /// A webhook's principal answers with an empty context, checked and
    /// returned before either query below ever runs: a webhook holds no
    /// roles at all, not even `@everyone`'s base grant, so an `@everyone`
    /// role that happens to carry a broad bit (ADMINISTRATOR,
    /// MENTION_EVERYONE) can never reach it by accident. Every
    /// base-permission check in this crate goes through this function, so
    /// this one guard is the whole of that enforcement. See
    /// `docs/decisions/0030-incoming-webhooks.md`.
    pub(super) async fn load_roles(&self, user_id: UserId) -> anyhow::Result<RoleContext> {
        // Checked first; see this function's own doc comment.
        let principal = sqlx::query!(
            r#"SELECT u.is_webhook AS "is_webhook!: i64",
                      CASE WHEN u.connector_principal = 1
                      THEN COALESCE((SELECT CASE WHEN m.enabled = 1 THEN COALESCE(m.connector_permissions, 0) ELSE 0 END
                                     FROM installed_modules m
                                     WHERE m.bot_user_id = u.id AND m.provider = 'connector'), 0)
                      ELSE (SELECT CASE WHEN m.enabled = 1 THEN COALESCE(m.connector_permissions, 0) ELSE 0 END
                            FROM installed_modules m
                            WHERE m.bot_user_id = u.id AND m.provider = 'connector') END
                      AS "cap: Permissions",
                      EXISTS (SELECT 1 FROM trial_accounts t WHERE t.user_id = u.id) AS "trial!: bool"
               FROM users u WHERE u.id = ?"#,
            user_id
        )
        .fetch_optional(&self.pool)
        .await?;
        let (is_webhook, cap, trial) =
            principal.map_or((0, None, false), |p| (p.is_webhook, p.cap, p.trial));
        if is_webhook != 0 {
            return Ok(RoleContext::webhook());
        }

        let (everyone_id, everyone_perms) = self.everyone_role().await?;
        let owner = self.space_owner().await? == Some(user_id);

        let rows = sqlx::query!(
            r#"SELECT r.id AS "id!: RoleId", r.permissions AS "permissions!: Permissions"
               FROM roles r
               JOIN member_roles mr ON mr.role_id = r.id
               WHERE mr.user_id = ? AND r.is_everyone = 0"#,
            user_id
        )
        .fetch_all(&self.pool)
        .await?;

        let role_perms = rows.iter().map(|r| r.permissions).collect();
        let role_ids = rows.iter().map(|r| r.id.0).collect();

        Ok(RoleContext {
            everyone_id,
            everyone_perms,
            role_perms,
            role_ids,
            owner,
            cap: connector_cap::effective_for(cap, trial),
            webhook: false,
            approved_for_threads: false,
        })
    }
}

impl Store {
    /// The `@everyone` role's id and base permissions; at most one such role
    /// exists (a partial unique index enforces it), so `LIMIT 1` is
    /// deterministic. `(None, NONE)` before the deployment bootstraps.
    pub(crate) async fn everyone_role(&self) -> anyhow::Result<(Option<Uuid>, Permissions)> {
        let everyone = sqlx::query!(
            r#"SELECT id AS "id!: RoleId", permissions AS "permissions!: Permissions"
               FROM roles WHERE is_everyone = 1 LIMIT 1"#
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(match everyone {
            Some(row) => (Some(row.id.0), row.permissions),
            None => (None, Permissions::NONE),
        })
    }
}
