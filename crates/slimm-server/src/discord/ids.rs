// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Snowflake to UUID and back, for one kind of object at a time.
//!
//! The rule is `slimm_discord::ids`. What it cannot say is stored: see migration
//! 0320 and [`Store::set_discord_override`], the only way to add an exception.

use slimm_discord::ids::{EPOCH_MS, Kind, Snowflake};
use uuid::Uuid;

use crate::ids::{ChannelId, EmojiId, MessageId, RoleId, UserId};
use crate::store::{Store, now_ms};

/// How many numbers are tried for an id that needs one of its own.
const TRIES: u64 = 64;

/// Translates ids against one store. A thin handle, made wherever it is needed.
#[derive(Clone, Copy)]
pub(crate) struct Ids<'a>(pub(crate) &'a Store);

impl Ids<'_> {
    /// The server's own number, which its everyone role shares.
    pub(crate) async fn guild(self) -> anyhow::Result<Snowflake> {
        let Some(everyone) = self.0.everyone_role_id().await? else {
            anyhow::bail!("this Space has no owner yet");
        };
        match self.0.discord_override_of(Kind::Guild, everyone).await? {
            Some(claimed) => Ok(claimed),
            None => self.out(Kind::Guild, everyone).await,
        }
    }

    pub(crate) async fn is_guild(self, id: Snowflake) -> anyhow::Result<bool> {
        Ok(self.guild().await? == id)
    }

    pub(crate) async fn user(self, id: UserId) -> anyhow::Result<Snowflake> {
        self.out(Kind::User, id.0).await
    }

    pub(crate) async fn role(self, id: RoleId) -> anyhow::Result<Snowflake> {
        match self.0.everyone_role_id().await? == Some(id.0) {
            true => self.guild().await,
            false => self.out(Kind::Role, id.0).await,
        }
    }

    pub(crate) async fn message(self, id: MessageId) -> anyhow::Result<Snowflake> {
        self.out(Kind::Message, id.0).await
    }

    pub(crate) async fn emoji(self, id: EmojiId) -> anyhow::Result<Snowflake> {
        self.out(Kind::Emoji, id.0).await
    }

    /// A thread carries the number of the message it hangs off.
    pub(crate) async fn channel(self, id: ChannelId) -> anyhow::Result<Snowflake> {
        match self.0.parent_message_of(id.0).await? {
            Some(parent) => self.message(MessageId(parent)).await,
            None => self.out(Kind::Channel, id.0).await,
        }
    }

    /// The snowflake of any object, by the rule or its stored exception.
    pub(crate) async fn out(self, kind: Kind, id: Uuid) -> anyhow::Result<Snowflake> {
        if let Some(stored) = self.0.discord_override_of(kind, id).await? {
            return Ok(stored);
        }
        match Snowflake::from_uuid(id) {
            Some(by_rule) => Ok(by_rule),
            None => self.assign(kind, id).await,
        }
    }

    /// Stores a number of its own for an id the rule cannot translate.
    async fn assign(self, kind: Kind, id: Uuid) -> anyhow::Result<Snowflake> {
        let since = u64::try_from(now_ms()).unwrap_or(EPOCH_MS) - EPOCH_MS;
        for step in 0..TRIES {
            let low = (id.as_u128() as u64).wrapping_add(step) & 0x3F_FFFF;
            let candidate = Snowflake((since << 22) | low);
            if self.0.discord_rows_at(kind, candidate).await?.is_empty()
                && self.0.set_discord_override(kind, candidate, id).await?
            {
                return Ok(candidate);
            }
        }
        anyhow::bail!("no free snowflake for {id}")
    }

    pub(crate) async fn find_user(self, id: Snowflake) -> anyhow::Result<Option<UserId>> {
        Ok(self.find(Kind::User, id).await?.map(UserId))
    }

    pub(crate) async fn find_message(self, id: Snowflake) -> anyhow::Result<Option<MessageId>> {
        Ok(self.find(Kind::Message, id).await?.map(MessageId))
    }

    pub(crate) async fn find_emoji(self, id: Snowflake) -> anyhow::Result<Option<EmojiId>> {
        Ok(self.find(Kind::Emoji, id).await?.map(EmojiId))
    }

    pub(crate) async fn find_role(self, id: Snowflake) -> anyhow::Result<Option<RoleId>> {
        let found = match self.is_guild(id).await? {
            true => self.0.everyone_role_id().await?,
            false => self.find(Kind::Role, id).await?,
        };
        Ok(found.map(RoleId))
    }

    /// A channel, or the thread on the message with this number.
    pub(crate) async fn find_channel(self, id: Snowflake) -> anyhow::Result<Option<ChannelId>> {
        if let Some(channel) = self.find(Kind::Channel, id).await? {
            return Ok(Some(ChannelId(channel)));
        }
        let Some(parent) = self.find(Kind::Message, id).await? else {
            return Ok(None);
        };
        Ok(self.0.thread_of_message(parent).await?.map(ChannelId))
    }

    /// The row a snowflake names. Of two that share a number the older id keeps it,
    /// and the other gets one of its own the moment that is noticed.
    pub(crate) async fn find(self, kind: Kind, id: Snowflake) -> anyhow::Result<Option<Uuid>> {
        if let Some(stored) = self.0.discord_override_at(kind, id).await? {
            return Ok(Some(stored));
        }
        let mut owner = None;
        for row in self.0.discord_rows_at(kind, id).await? {
            if self.0.discord_override_of(kind, row).await?.is_some() {
                continue;
            }
            match owner {
                None => owner = Some(row),
                Some(_) => drop(self.assign(kind, row).await?),
            }
        }
        Ok(owner)
    }
}
