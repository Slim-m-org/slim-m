// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A person's last word about their call, which is all that says whether a client may bring it
//! back by itself. A person's own join or hang-up writes here, and whoever moves or removes them.

use sqlx::Row;

use super::{Store, now_ms};
use crate::ids::{ChannelId, DeviceId, UserId};
use crate::voice::VoiceDevice;

/// The device on record once they were removed: no device of theirs, so none comes back.
const REMOVED: DeviceId = DeviceId(uuid::Uuid::nil());

/// The same once their call ended under them, as a ring does; nobody removed them.
const ENDED: DeviceId = DeviceId(uuid::Uuid::from_u128(1));

const DAY_MS: i64 = 24 * 60 * 60 * 1000;
const HANG_UP_KEPT_MS: i64 = DAY_MS;
const CHOICE_KEPT_MS: i64 = 30 * DAY_MS;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CallChoice {
    pub channel_id: ChannelId,
    pub device: VoiceDevice,
    /// The device they hung up on since, which can be another than the one that holds the call.
    pub hung_up_on: Option<DeviceId>,
    pub changed_at: i64,
}

impl CallChoice {
    /// Whether a removal is the last word, and not the person's own hang-up.
    pub fn is_removal(&self) -> bool {
        self.hung_up_on == Some(REMOVED)
    }

    /// Whether the last word is that the call ended, and nobody's choice.
    pub fn is_ended(&self) -> bool {
        self.hung_up_on == Some(ENDED)
    }
}

impl Store {
    /// `user_id` chose the call in `channel_id` on `device`.
    pub async fn choose_call(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        device: &VoiceDevice,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO voice_call_choices (user_id, channel_id, device_id, tab, hung_up_on, changed_at)
             VALUES (?, ?, ?, ?, NULL, ?)
             ON CONFLICT (user_id) DO UPDATE SET channel_id = excluded.channel_id,
                 device_id = excluded.device_id, tab = excluded.tab, hung_up_on = NULL,
                 changed_at = excluded.changed_at",
        )
        .bind(user_id.0)
        .bind(channel_id.0)
        .bind(device.device_id.0)
        .bind(device.tab.as_deref())
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// `user_id` hung up the call in `channel_id` on `device_id`. A goodbye to a call they have
    /// since left for another, or joined again within the last `left_ms`, changes nothing, and
    /// neither does that of an app that was put out or whose call ended; one to a call from before this record is kept.
    pub async fn hang_up_call(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        device_id: DeviceId,
        left_ms: u64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO voice_call_choices (user_id, channel_id, device_id, tab, hung_up_on, changed_at)
             VALUES (?1, ?2, ?3, NULL, ?3, ?4)
             ON CONFLICT (user_id) DO UPDATE SET hung_up_on = excluded.hung_up_on,
                 changed_at = excluded.changed_at
             WHERE channel_id = excluded.channel_id AND changed_at <= excluded.changed_at
                 AND device_id NOT IN (?5, ?6)",
        )
        .bind(user_id.0)
        .bind(channel_id.0)
        .bind(device_id.0)
        .bind(now_ms().saturating_sub(i64::try_from(left_ms).unwrap_or(i64::MAX)))
        .bind(REMOVED.0)
        .bind(ENDED.0)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// `user_id` was taken out of the call in `channel_id` at `at`: only their own Join brings them
    /// back. One they chose since, or elsewhere, is left alone. A bot has no choices to record.
    pub async fn remove_from_call(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        at: i64,
    ) -> anyhow::Result<()> {
        self.close_call(user_id, channel_id, REMOVED, at).await
    }

    /// [`Self::remove_from_call`] for a call that ended under `user_id`.
    pub async fn end_call_for(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        at: i64,
    ) -> anyhow::Result<()> {
        self.close_call(user_id, channel_id, ENDED, at).await
    }

    async fn close_call(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        word: DeviceId,
        at: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO voice_call_choices (user_id, channel_id, device_id, tab, hung_up_on, changed_at)
             SELECT ?1, ?2, ?3, NULL, ?3, ?4
              WHERE NOT EXISTS (SELECT 1 FROM users WHERE id = ?1 AND is_bot = 1)
             ON CONFLICT (user_id) DO UPDATE SET device_id = excluded.device_id, tab = NULL,
                 hung_up_on = excluded.hung_up_on, changed_at = excluded.changed_at
             WHERE channel_id = excluded.channel_id AND changed_at <= excluded.changed_at",
        )
        .bind(user_id.0)
        .bind(channel_id.0)
        .bind(word.0)
        .bind(at)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The same for whichever call `user_id` is on, unless they hung it up themselves.
    pub async fn remove_from_every_call(&self, user_id: UserId) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE voice_call_choices SET device_id = ?2, tab = NULL, hung_up_on = ?2, changed_at = ?3
              WHERE user_id = ?1 AND hung_up_on IS NULL",
        )
        .bind(user_id.0)
        .bind(REMOVED.0)
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Somebody moved `user_id`: the call they chose is in `to` now, on the same device.
    pub async fn move_call_choice(
        &self,
        user_id: UserId,
        from: ChannelId,
        to: ChannelId,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE voice_call_choices SET channel_id = ?
             WHERE user_id = ? AND channel_id = ? AND hung_up_on IS NULL",
        )
        .bind(to.0)
        .bind(user_id.0)
        .bind(from.0)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Forgets choices too old to matter: a hang-up outlives every token a device could still walk
    /// back in on, and a call never left is long gone by then. With no choice nothing comes back.
    pub async fn sweep_call_choices(&self) -> anyhow::Result<u64> {
        let now = now_ms();
        let swept = sqlx::query(
            "DELETE FROM voice_call_choices
             WHERE changed_at < CASE WHEN hung_up_on IS NULL THEN ? ELSE ? END",
        )
        .bind(now - CHOICE_KEPT_MS)
        .bind(now - HANG_UP_KEPT_MS)
        .execute(&self.writer)
        .await?;
        Ok(swept.rows_affected())
    }

    pub async fn call_choice(&self, user_id: UserId) -> anyhow::Result<Option<CallChoice>> {
        let row = sqlx::query(
            "SELECT channel_id, device_id, tab, hung_up_on, changed_at
             FROM voice_call_choices WHERE user_id = ?",
        )
        .bind(user_id.0)
        .fetch_optional(&self.pool)
        .await?;
        let read = |row: sqlx::sqlite::SqliteRow| -> Result<CallChoice, sqlx::Error> {
            Ok(CallChoice {
                channel_id: ChannelId(row.try_get("channel_id")?),
                device: VoiceDevice {
                    device_id: DeviceId(row.try_get("device_id")?),
                    tab: row.try_get("tab")?,
                },
                hung_up_on: row
                    .try_get::<Option<uuid::Uuid>, _>("hung_up_on")?
                    .map(DeviceId),
                changed_at: row.try_get("changed_at")?,
            })
        };
        Ok(row.map(read).transpose()?)
    }
}
