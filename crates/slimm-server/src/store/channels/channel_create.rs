// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channel creation: the idempotent-by-id insert, its convenience
//! server-minted form, and the optional private-at-creation overwrites.
//!
//! Split out of [`super`], which keeps the rest of a channel's CRUD
//! (fetch, rename, soft-delete), once the private-channel overwrite writes
//! pushed that module past the file budget.

use slimm_discord::ids::Kind;
use sqlx::SqliteExecutor;

use super::super::discord::ids::settle_number;
use super::super::permissions::{everyone_role_id, set_overwrite};
use super::super::{
    CANVAS_CHANNEL_KIND, Channel, Store, TEXT_CHANNEL_KIND, VOICE_CHANNEL_KIND, now_ms,
};
use super::channel_row::ChannelRow;
use crate::ids::{ChannelCategoryId, ChannelId, UserId};
use crate::notifications::NotificationPreference;
use crate::permissions::Permissions;

/// Why creating a channel by id failed outright, rather than succeeding
/// fresh or as a retry.
#[derive(Debug)]
pub enum CreateChannelError {
    /// This id already names a DM or a thread, not a POST /channels-creatable
    /// channel. `channels` holds all three kinds under one id namespace, so a
    /// colliding id must never be handed back as if it were the caller's own
    /// text/voice channel - the same reason
    /// [`super::super::messages::SendError::IdConflict`] refuses to alias a foreign
    /// message rather than returning it.
    IdConflict,
    /// This id named a channel that has since been deleted. Not a retry: the
    /// channel is gone for every reader, so answering with it would report a
    /// success that left nothing behind.
    Deleted,
    /// `category_id` named a category that does not exist, or one that has
    /// been deleted - categories are soft-deleted, so the column's own
    /// `REFERENCES` still accepts a dead id. Refused rather than filed as
    /// uncategorised: a client asking for a specific section and silently
    /// getting a different one is worse than an error it can show, and
    /// deleting a category nulls `category_id` on its channels precisely so
    /// none is left pointing at it.
    UnknownCategory,
    /// Asked to create a private channel, but no `@everyone` role exists yet
    /// to deny VIEW_CHANNEL against. Not reachable through `POST /channels`:
    /// MANAGE_CHANNELS never holds on a deployment that has not bootstrapped
    /// one. Kept as a real refusal rather than silently skipping the deny,
    /// because a "private" channel with nothing making it private would be
    /// worse than an error.
    MissingEveryoneRole,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for CreateChannelError {
    fn from(err: sqlx::Error) -> Self {
        CreateChannelError::Internal(err.into())
    }
}

impl From<anyhow::Error> for CreateChannelError {
    fn from(err: anyhow::Error) -> Self {
        CreateChannelError::Internal(err)
    }
}

/// The outcome of a create, which is idempotent by client-supplied id and so
/// may be a retry; see [`Store::create_channel_with_id`].
#[derive(Debug, Clone)]
pub struct CreatedChannel {
    pub channel: Channel,
    /// False when this id already named a channel, so the call was a retry
    /// of a create that already succeeded. The caller publishes
    /// `ChannelCreated` only when this is true, or a retry would wake every
    /// connected client a second time for a channel they already know about.
    pub fresh: bool,
}

/// What a new channel starts out with, beyond its name and kind.
#[derive(Debug, Clone, Copy, Default)]
pub struct ChannelDefaults {
    pub join_muted: bool,
    pub creates_rooms: bool,
    /// Voice channels: the call has a board.
    pub canvas_enabled: bool,
    /// Canvas channels: the board has a call.
    pub voice_enabled: bool,
    pub notification: NotificationPreference,
}

impl Store {
    /// Creates a channel and seeds its sequence counters, idempotent by `id`
    /// like a message send. It takes the next channel position and writes
    /// `private_to` and `defaults` in the same transaction, so nobody can
    /// see a channel before it is private or flagged. A deleted or
    /// differently shaped row under the same id is an error, not a 500.
    pub async fn create_channel_with_id(
        &self,
        id: ChannelId,
        name: &str,
        kind: &str,
        category_id: Option<ChannelCategoryId>,
        private_to: Option<UserId>,
        defaults: ChannelDefaults,
    ) -> Result<CreatedChannel, CreateChannelError> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;

        // Probes including a deleted row; see this function's doc for why.
        if let Some(existing) = fetch_channel_by_id(&mut *tx, id).await? {
            tx.commit().await?;
            let creatable_kind = matches!(
                existing.kind.as_str(),
                TEXT_CHANNEL_KIND | VOICE_CHANNEL_KIND | CANVAS_CHANNEL_KIND
            ) && existing.parent_message_id.is_none();
            if !creatable_kind {
                return Err(CreateChannelError::IdConflict);
            }
            if channel_is_deleted(&self.pool, id).await? {
                return Err(CreateChannelError::Deleted);
            }
            return Ok(CreatedChannel {
                channel: existing,
                fresh: false,
            });
        }

        let new = NewChannel {
            id,
            name,
            kind,
            category_id,
            defaults,
        };
        let channel = match insert_channel_in_tx(&mut tx, &new, now).await {
            Ok(channel) => channel,
            Err(err) => {
                tx.commit().await?;
                return Err(err);
            }
        };

        if let Some(creator_id) = private_to {
            let everyone_id = everyone_role_id(&mut *tx)
                .await?
                .ok_or(CreateChannelError::MissingEveryoneRole)?;
            set_overwrite(
                &mut *tx,
                id,
                "role",
                everyone_id,
                Permissions::NONE,
                Permissions::VIEW_CHANNEL,
            )
            .await?;
            set_overwrite(
                &mut *tx,
                id,
                "member",
                creator_id.0,
                Permissions::VIEW_CHANNEL,
                Permissions::NONE,
            )
            .await?;
        } else if let Some(category_id) = category_id {
            // A channel with no audience of its own takes its category's; see decision 0064.
            super::super::category_overwrites::copy_category_overwrites(&mut tx, id, category_id)
                .await?;
        }

        tx.commit().await?;
        Ok(CreatedChannel {
            channel,
            fresh: true,
        })
    }

    /// Creates a channel with a server-minted id; see
    /// [`Store::create_channel_with_id`] for the idempotent form a caller
    /// with a client-supplied id wants instead.
    ///
    /// [`CreateChannelError::IdConflict`] cannot happen here: a freshly
    /// generated UUIDv7 cannot already name a DM or a thread. Neither can
    /// [`CreateChannelError::UnknownCategory`] or
    /// [`CreateChannelError::MissingEveryoneRole`], since this form never
    /// names a category and never asks for a private channel. The only error
    /// this ever actually surfaces is `Internal`.
    pub async fn create_channel(&self, name: &str, kind: &str) -> anyhow::Result<Channel> {
        match self
            .create_channel_with_id(
                ChannelId::generate(),
                name,
                kind,
                None,
                None,
                ChannelDefaults::default(),
            )
            .await
        {
            Ok(created) => Ok(created.channel),
            Err(CreateChannelError::IdConflict) => {
                anyhow::bail!("a freshly generated channel id collided with an existing row")
            }
            Err(CreateChannelError::Deleted) => {
                anyhow::bail!("a freshly generated channel id named a deleted channel")
            }
            Err(CreateChannelError::UnknownCategory) => {
                anyhow::bail!("uncategorised create reported an unknown category")
            }
            Err(CreateChannelError::MissingEveryoneRole) => {
                anyhow::bail!("a public create reported a missing everyone role")
            }
            Err(CreateChannelError::Internal(err)) => Err(err),
        }
    }
}

/// What a new channel row needs; its audience is the caller's to write after.
#[derive(Clone, Copy)]
pub(in crate::store) struct NewChannel<'a> {
    pub id: ChannelId,
    pub name: &'a str,
    pub kind: &'a str,
    pub category_id: Option<ChannelCategoryId>,
    pub defaults: ChannelDefaults,
}

/// Inserts the channel row at the next position with its seq counters, inside the caller's write transaction.
///
/// Writes no overwrites, so a caller that fails afterwards rolls back everything by dropping the transaction.
pub(in crate::store) async fn insert_channel_in_tx(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    new: &NewChannel<'_>,
    now: i64,
) -> Result<Channel, CreateChannelError> {
    let NewChannel {
        id,
        name,
        kind,
        category_id,
        defaults,
    } = *new;
    let position = sqlx::query_scalar!(
        r#"SELECT COALESCE(MAX(position), -1) + 1 AS "next!: i64" FROM channels
           WHERE deleted_at IS NULL AND kind != 'dm' AND parent_message_id IS NULL"#
    )
    .fetch_one(&mut **tx)
    .await?;
    // Live only, and checked by hand: categories are soft-deleted, so the column's `REFERENCES` would still accept a dead one.
    if let Some(category_id) = category_id {
        let known = sqlx::query_scalar!(
            r#"SELECT 1 AS "hit!: i64" FROM channel_categories
               WHERE id = ? AND deleted_at IS NULL"#,
            category_id
        )
        .fetch_optional(&mut **tx)
        .await?;
        if known.is_none() {
            return Err(CreateChannelError::UnknownCategory);
        }
    }

    let default_notification = defaults.notification.as_str();
    sqlx::query!(
        "INSERT INTO channels (id, name, kind, position, created_at, category_id, join_muted, default_notification, creates_rooms, canvas_enabled, voice_enabled) \
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        id,
        name,
        kind,
        position,
        now,
        category_id,
        defaults.join_muted,
        default_notification,
        defaults.creates_rooms,
        defaults.canvas_enabled,
        defaults.voice_enabled
    )
    .execute(&mut **tx)
    .await?;
    settle_number(tx, Kind::Channel, id.0, now).await?;
    sqlx::query!(
        "INSERT INTO channel_seq_counters (channel_id, stream, next_seq)
         VALUES (?, 'message', 1), (?, 'canvas', 1)",
        id,
        id
    )
    .execute(&mut **tx)
    .await?;
    Ok(Channel {
        id,
        name: name.to_owned(),
        kind: kind.to_owned(),
        topic: None,
        position,
        parent_message_id: None,
        // Whatever the caller filed it under; there is no default category (docs/decisions/0006).
        category_id,
        created_at: now,
        // The column default; a fresh channel has no slow mode set yet.
        slow_mode_seconds: 0,
        join_muted: defaults.join_muted,
        canvas_enabled: defaults.canvas_enabled,
        voice_enabled: defaults.voice_enabled,
        default_notification: defaults.notification,
        room: super::super::ChannelRoom {
            creates_rooms: defaults.creates_rooms,
            ..Default::default()
        },
    })
}

async fn channel_is_deleted(pool: &sqlx::SqlitePool, id: ChannelId) -> anyhow::Result<bool> {
    let deleted_at = sqlx::query_scalar!("SELECT deleted_at FROM channels WHERE id = ?", id)
        .fetch_one(pool)
        .await?;
    Ok(deleted_at.is_some())
}

/// Fetches a channel by id, live or deleted, over any executor - the pool for
/// [`super::Store::channel_including_deleted`], or an open
/// transaction for the id probe inside [`Store::create_channel_with_id`].
pub(in crate::store) async fn fetch_channel_by_id<'e, E>(
    executor: E,
    id: ChannelId,
) -> anyhow::Result<Option<Channel>>
where
    E: SqliteExecutor<'e>,
{
    let row = sqlx::query_as!(
        ChannelRow,
        r#"SELECT id AS "id!: ChannelId", name AS "name!", kind AS "kind!", topic,
                  position AS "position!: i64",
                  parent_message_id AS "parent_message_id: crate::ids::MessageId",
                  category_id AS "category_id: crate::ids::ChannelCategoryId",
                  created_at AS "created_at!",
                  slow_mode_seconds AS "slow_mode_seconds!: i64",
                  join_muted AS "join_muted!: bool",
                  canvas_enabled AS "canvas_enabled!: bool",
                  voice_enabled AS "voice_enabled!: bool",
                  default_notification AS "default_notification!",
                  creates_rooms AS "creates_rooms!: bool",
                  user_limit AS "user_limit!: i64",
                  room_owner_id AS "room_owner_id: crate::ids::UserId",
                  room_lobby_id AS "room_lobby_id: ChannelId",
                  room_locked AS "room_locked!: bool"
           FROM channels WHERE id = ?"#,
        id
    )
    .fetch_optional(executor)
    .await?;
    Ok(row.map(Channel::from))
}
