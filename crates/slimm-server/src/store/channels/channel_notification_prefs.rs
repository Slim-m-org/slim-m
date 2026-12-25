// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Persistence for a per-(user, channel) override of the account-wide
//! notification preference (`store/notifications.rs`).
//!
//! Read singly nowhere: the effective answer push fan-out cares about is
//! resolved in one query, [`Store::channel_notification_preferences`], which
//! `COALESCE`s a channel's own override over the account default rather than
//! two round trips - the choke point `notifications.rs`'s own doc comment
//! already names as where a future per-channel table would resolve. Read in
//! bulk by `GET /notification-preferences/channels` for the caller's own
//! settings screen and rail glyphs.

use std::collections::HashMap;

use sqlx::QueryBuilder;

use super::super::{Store, now_ms};
use crate::ids::{ChannelId, UserId};
use crate::notifications::NotificationPreference;

impl Store {
    /// Sets or replaces `user_id`'s override for `channel_id`. `Everything` is
    /// a real override: a read-only channel or a bot's post defaults to mentions.
    pub async fn set_channel_notification_preference(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        preference: NotificationPreference,
    ) -> anyhow::Result<()> {
        let value = preference.as_str();
        let now = now_ms();
        sqlx::query!(
            "INSERT INTO channel_notification_prefs (user_id, channel_id, preference, updated_at)
             VALUES (?, ?, ?, ?)
             ON CONFLICT (user_id, channel_id)
             DO UPDATE SET preference = excluded.preference, updated_at = excluded.updated_at",
            user_id,
            channel_id,
            value,
            now,
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Clears `user_id`'s override for `channel_id`, reverting the channel
    /// to the account default. Idempotent: clearing an override that never
    /// existed, or a channel that no longer does, is not an error.
    pub async fn clear_channel_notification_preference(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<()> {
        sqlx::query!(
            "DELETE FROM channel_notification_prefs WHERE user_id = ? AND channel_id = ?",
            user_id,
            channel_id,
        )
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// `user_id`'s own override for `channel_id`, or `None` when the channel
    /// is following the account default.
    pub async fn channel_notification_preference(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> anyhow::Result<Option<NotificationPreference>> {
        let row = sqlx::query!(
            "SELECT preference FROM channel_notification_prefs
             WHERE user_id = ? AND channel_id = ?",
            user_id,
            channel_id,
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|r| NotificationPreference::parse(&r.preference).unwrap_or_default()))
    }

    /// Every channel `user_id` has overridden, for their own settings screen
    /// and the rail's muted glyph - a channel following the account default
    /// carries no row and is absent here.
    pub async fn list_channel_notification_preferences(
        &self,
        user_id: UserId,
    ) -> anyhow::Result<Vec<(ChannelId, NotificationPreference)>> {
        let rows = sqlx::query!(
            r#"SELECT channel_id AS "channel_id: ChannelId", preference
               FROM channel_notification_prefs WHERE user_id = ?"#,
            user_id,
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| {
                (
                    r.channel_id,
                    NotificationPreference::parse(&r.preference).unwrap_or_default(),
                )
            })
            .collect())
    }

    /// The effective preference for each of `user_ids` in `channel_id`: that
    /// user's own override for this channel if they have set one, else the one
    /// they set on `parent_channel_id`, else their account default - one query
    /// rather than a preference lookup plus a second one, the batched shape [`Store::roles_for_users`] already uses. An id absent
    /// from the map (deleted mid-fan-out) is read as the default at the call
    /// site, the same contract every sibling batched lookup in this crate
    /// follows.
    ///
    /// `parent_channel_id` is a thread's parent channel, and `None` for every
    /// other channel. A thread is its own channel row, so without that second
    /// step muting a channel would only mute the part of the conversation that
    /// nobody replied to in a thread; the thread's own override still wins
    /// when one exists, since it is the more specific answer.
    ///
    /// Below those, a mute on the channel's category or its parent category
    /// (`store/category_mutes.rs`) silences it; a thread follows its parent's category.
    ///
    /// A member with no row of their own gets the stricter of the channel's
    /// default (`channels.default_notification`, its parent's for a thread)
    /// and their account preference, so a default only ever narrows. It is
    /// resolved here, never written into a row, so editing it leaves every
    /// member's own choices alone. A voice or canvas channel's chat, and a
    /// thread off one, is never louder than mentions for such a member (decisions 0049 and 0139).
    ///
    /// This is the one place `crate::push::recipients::narrow_for_notification_preference`
    /// reads a preference from, replacing the account-only lookup it used
    /// before a channel override existed to consult.
    pub async fn channel_notification_preferences(
        &self,
        channel_id: ChannelId,
        parent_channel_id: Option<ChannelId>,
        user_ids: &[UserId],
    ) -> anyhow::Result<HashMap<UserId, NotificationPreference>> {
        Ok(self
            .channel_notification_choices(channel_id, parent_channel_id, user_ids)
            .await?
            .into_iter()
            .map(|(id, choice)| (id, choice.preference))
            .collect())
    }

    /// [`Store::channel_notification_preferences`], also saying whether each
    /// answer is an override set on this channel (or its thread parent) rather
    /// than the account default, which the push gate treats differently in a
    /// channel the reader cannot post in.
    pub async fn channel_notification_choices(
        &self,
        channel_id: ChannelId,
        parent_channel_id: Option<ChannelId>,
        user_ids: &[UserId],
    ) -> anyhow::Result<HashMap<UserId, NotificationChoice>> {
        if user_ids.is_empty() {
            return Ok(HashMap::new());
        }

        use sqlx::Row;
        let mut preferences = HashMap::with_capacity(user_ids.len());
        for chunk in user_ids.chunks(crate::store::MAX_IDS_PER_QUERY) {
            // Built, not a fixed `query!`: the id list is variable length; see `user_profiles`.
            let mut builder = QueryBuilder::new(
                "SELECT u.id AS id, \
                 COALESCE(c.preference, p.preference, CASE WHEN EXISTS (SELECT 1 FROM category_mutes m \
                   WHERE m.user_id = u.id AND m.category_id IN (d.category_id, d.category_parent_id)) \
                   THEN 'nothing' END, CASE \
                   WHEN 'nothing' IN (d.level, u.notification_preference) THEN 'nothing' \
                   WHEN 'mentions' IN (d.level, d.voice_level, u.notification_preference) THEN 'mentions' \
                   ELSE 'everything' END) AS preference, \
                 COALESCE(c.preference, p.preference) IS NOT NULL AS overridden \
                 FROM users u \
                 LEFT JOIN (SELECT COALESCE(pc.default_notification, cc.default_notification) AS level, \
                   CASE WHEN COALESCE(pc.kind, cc.kind) IN ('voice', 'canvas') THEN 'mentions' END AS voice_level, \
                   cat.id AS category_id, cat.parent_id AS category_parent_id \
                   FROM channels cc LEFT JOIN channels pc ON pc.id = ",
            );
            builder.push_bind(parent_channel_id);
            builder.push(
                " LEFT JOIN channel_categories cat \
                 ON cat.id = COALESCE(pc.category_id, cc.category_id) AND cat.deleted_at IS NULL \
                 WHERE cc.id = ",
            );
            builder.push_bind(channel_id);
            builder.push(
                ") d ON 1 \
                 LEFT JOIN channel_notification_prefs c ON c.user_id = u.id AND c.channel_id = ",
            );
            builder.push_bind(channel_id);
            builder.push(
                " LEFT JOIN channel_notification_prefs p ON p.user_id = u.id AND p.channel_id = ",
            );
            builder.push_bind(parent_channel_id);
            builder.push(" WHERE u.deleted_at IS NULL AND u.id IN (");
            let mut separated = builder.separated(", ");
            for id in chunk {
                separated.push_bind(*id);
            }
            builder.push(")");

            let rows = builder.build().fetch_all(&self.pool).await?;
            for row in rows {
                let id: UserId = row.try_get("id")?;
                let raw: String = row.try_get("preference")?;
                let choice = NotificationChoice {
                    preference: NotificationPreference::parse(&raw).unwrap_or_default(),
                    overridden: row.try_get("overridden")?,
                };
                preferences.insert(id, choice);
            }
        }
        Ok(preferences)
    }
}

/// One reader's effective notification preference for a channel, and whether
/// they chose it for this channel (or its thread parent) specifically.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NotificationChoice {
    pub preference: NotificationPreference,
    pub overridden: bool,
}
