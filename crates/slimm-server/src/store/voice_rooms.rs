// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Temporary voice rooms (decision 0065): a lobby makes one room per person,
//! which keeps a copy of its overwrites, and an emptied room is removed.

use uuid::Uuid;

use super::{Channel, Store, now_ms};
use crate::ids::{ChannelId, UserId};

/// What a temporary room is called where its owner must not be named.
pub const NEUTRAL_ROOM_NAME: &str = "Voice room";

/// Replaces each live room's overwrites with `lobby`'s; every write to a lobby's
/// rows calls it in the same transaction, so a room never lets in anyone its lobby does not.
pub(super) async fn copy_lobby_overwrites_into_rooms(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    lobby: ChannelId,
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "DELETE FROM channel_overwrites WHERE channel_id IN
           (SELECT id FROM channels WHERE room_lobby_id = ? AND deleted_at IS NULL)",
        lobby
    )
    .execute(&mut **tx)
    .await?;
    sqlx::query!(
        "INSERT INTO channel_overwrites (channel_id, target_type, target_id, allow, deny)
         SELECT r.id, o.target_type, o.target_id, o.allow, o.deny
         FROM channels r JOIN channel_overwrites o ON o.channel_id = r.room_lobby_id
         WHERE r.room_lobby_id = ? AND r.deleted_at IS NULL",
        lobby
    )
    .execute(&mut **tx)
    .await?;
    Ok(())
}

impl Store {
    /// The live rooms `lobby` made, which a change to its overwrites changes too.
    pub async fn live_rooms_of(&self, lobby: ChannelId) -> anyhow::Result<Vec<ChannelId>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT id AS "id!: ChannelId" FROM channels
               WHERE room_lobby_id = ? AND deleted_at IS NULL ORDER BY id"#,
            lobby
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// `owner`'s room beside `lobby`, made if they have none: same category and
    /// position (created later, so it sorts right after the lobby), and the lobby's
    /// overwrites. The flag says whether this call made it; the lookup shares the
    /// write transaction, so concurrent calls make one room.
    pub async fn open_voice_room(
        &self,
        lobby: &Channel,
        owner: UserId,
        name: &str,
    ) -> anyhow::Result<(Channel, bool)> {
        let id = ChannelId(Uuid::now_v7());
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let existing = sqlx::query_scalar!(
            r#"SELECT id AS "id!: ChannelId" FROM channels
               WHERE room_lobby_id = ? AND room_owner_id = ? AND deleted_at IS NULL
               ORDER BY created_at LIMIT 1"#,
            lobby.id,
            owner
        )
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(existing) = existing {
            tx.commit().await?;
            let room = self
                .channel(existing)
                .await?
                .ok_or_else(|| anyhow::anyhow!("the room found is missing"))?;
            return Ok((room, false));
        }
        sqlx::query!(
            "INSERT INTO channels
                (id, name, kind, position, created_at, category_id, room_owner_id, room_lobby_id, canvas_enabled, call_encrypted)
             VALUES (?, ?, 'voice', ?, ?, ?, ?, ?, ?, ?)",
            id,
            name,
            lobby.position,
            now,
            lobby.category_id,
            owner,
            lobby.id,
            lobby.canvas_enabled,
            lobby.call_encrypted
        )
        .execute(&mut *tx)
        .await?;
        copy_lobby_overwrites_into_rooms(&mut tx, lobby.id).await?;
        sqlx::query!(
            "INSERT INTO channel_seq_counters (channel_id, stream, next_seq)
             VALUES (?, 'message', 1), (?, 'canvas', 1)",
            id,
            id
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        let room = self
            .channel(id)
            .await?
            .ok_or_else(|| anyhow::anyhow!("the room just created is missing"))?;
        Ok((room, true))
    }

    /// Live rooms created before `before_ms`, for the sweep that removes the
    /// ones nobody is in.
    pub async fn voice_rooms_created_before(
        &self,
        before_ms: i64,
    ) -> anyhow::Result<Vec<ChannelId>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT id AS "id!: ChannelId" FROM channels
               WHERE (room_owner_id IS NOT NULL OR room_lobby_id IS NOT NULL)
                 AND deleted_at IS NULL AND created_at < ?"#,
            before_ms
        )
        .fetch_all(&self.pool)
        .await?)
    }
}
