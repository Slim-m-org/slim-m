// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a new channel begins with beside its name and kind, written in the transaction that
//! makes it, so nobody sees the channel without it.

use super::super::overwrites_batch::OverwriteBatchEntry;
use super::super::permissions::{everyone_role_id, set_overwrite};
use super::super::{Channel, category_overwrites};
use super::channel_create::CreateChannelError;
use crate::ids::UserId;
use crate::permissions::Permissions;

/// Who sees a new channel.
#[derive(Clone, Copy, Default)]
pub enum Audience<'a> {
    /// Whoever sees its category, and everybody without one.
    #[default]
    Inherited,
    /// Nobody but this person and administrators.
    PrivateTo(UserId),
    /// These rows, in place of the category's.
    Rows(&'a [OverwriteBatchEntry]),
}

#[derive(Clone, Copy, Default)]
pub struct Beginning<'a> {
    pub audience: Audience<'a>,
    pub topic: Option<&'a str>,
    pub slow_mode_seconds: i64,
    pub user_limit: i64,
}

type Tx<'t> = sqlx::Transaction<'t, sqlx::Sqlite>;

impl Beginning<'_> {
    pub(super) async fn write(
        &self,
        tx: &mut Tx<'_>,
        channel: &mut Channel,
    ) -> Result<(), CreateChannelError> {
        if self.topic.is_some() || self.slow_mode_seconds != 0 || self.user_limit != 0 {
            sqlx::query(
                "UPDATE channels SET topic = ?, slow_mode_seconds = ?, user_limit = ? WHERE id = ?",
            )
            .bind(self.topic)
            .bind(self.slow_mode_seconds)
            .bind(self.user_limit)
            .bind(channel.id)
            .execute(&mut **tx)
            .await?;
            channel.topic = self.topic.map(str::to_owned);
            channel.slow_mode_seconds = self.slow_mode_seconds;
            channel.room.user_limit = self.user_limit;
        }
        match self.audience {
            // A channel with no audience of its own takes its category's; see decision 0064.
            Audience::Inherited => {
                if let Some(category) = channel.category_id {
                    category_overwrites::copy_category_overwrites(tx, channel.id, category).await?;
                }
            }
            Audience::PrivateTo(creator) => shut(tx, channel, creator).await?,
            Audience::Rows(rows) => {
                for row in rows {
                    let (kind, target) = (row.target_type, row.target_id);
                    set_overwrite(&mut **tx, channel.id, kind, target, row.allow, row.deny).await?;
                }
            }
        }
        Ok(())
    }
}

async fn shut(
    tx: &mut Tx<'_>,
    channel: &Channel,
    creator: UserId,
) -> Result<(), CreateChannelError> {
    let everyone = everyone_role_id(&mut **tx).await?;
    let everyone = everyone.ok_or(CreateChannelError::MissingEveryoneRole)?;
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    set_overwrite(&mut **tx, channel.id, "role", everyone, none, view).await?;
    set_overwrite(&mut **tx, channel.id, "member", creator.0, view, none).await?;
    Ok(())
}
