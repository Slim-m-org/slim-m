// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one bot sees, as Discord's objects.
//!
//! A `View` lives as long as one request or one event and remembers what it read
//! in between, so nothing in it can grow old. What does not depend on the bot is in
//! [`Common`], which the sessions told of one event share. Everything about people and
//! messages comes from the native routes, asked as this bot.

use std::sync::Arc;

use super::Discord;
use super::ids::Ids;
use super::native::Native;
use super::origin::Origin;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{Channel, CustomEmoji, Role, Store};
use slimm_discord::ids::Snowflake;
use tokio::sync::OnceCell;
use uuid::Uuid;

mod audit;
mod channels;
mod common;
mod components;
mod embeds;
mod emoji;
mod guild;
mod invites;
mod layout;
mod messages;
mod people;
mod places;
mod polls;
mod presences;
mod private;
mod rights;
mod roles;
mod shown;
mod threads;
mod voice;

pub(crate) use audit::{AuditSight, people_of};
pub(crate) use common::Common;
pub(crate) use embeds::embed as wire_embed;
pub(crate) use emoji::native_reaction;
pub(crate) use people::picture_hash;
pub(crate) use places::Places;
pub(crate) use roles::nearest_color;
pub(crate) use shown::ToldMessage;
pub(crate) use threads::is_archived;

pub(crate) struct View {
    pub(crate) discord: Discord,
    /// Free of charge: what is looked up here, the bot did not ask for.
    native: Native,
    pub(crate) origin: Origin,
    channels: OnceCell<Vec<(Channel, Permissions)>>,
    /// The roles the bot has, everyone's among them.
    own_roles: OnceCell<Vec<Uuid>>,
    common: Arc<Common>,
}

impl View {
    pub(crate) fn new(discord: Discord, native: &Native, origin: Origin) -> Self {
        Self {
            discord,
            native: native.lookup(),
            origin,
            channels: OnceCell::new(),
            own_roles: OnceCell::new(),
            common: Arc::default(),
        }
    }

    /// Starts from what others read for the same event.
    pub(crate) fn sharing(mut self, common: Arc<Common>) -> Self {
        self.common = common;
        self
    }

    pub(crate) fn store(&self) -> &Store {
        &self.discord.app.store
    }

    pub(crate) fn ids(&self) -> Ids<'_> {
        Ids(self.store())
    }

    /// The bot itself, whose number is also its application's.
    pub(crate) fn bot(&self) -> UserId {
        self.native.ctx().user_id
    }

    pub(crate) async fn guild_id(&self) -> anyhow::Result<Snowflake> {
        self.common
            .guild_id
            .get_or_try_init(|| self.ids().guild())
            .await
            .copied()
    }

    pub(crate) async fn roles(&self) -> anyhow::Result<&[Role]> {
        let roles = self
            .common
            .roles
            .get_or_try_init(|| self.store().list_roles());
        Ok(roles.await?)
    }

    pub(crate) async fn custom_emoji(&self) -> anyhow::Result<&[CustomEmoji]> {
        let emoji = self
            .common
            .emoji
            .get_or_try_init(|| self.store().list_custom_emoji());
        Ok(emoji.await?)
    }

    /// Every channel this bot may see, with its rights there.
    pub(crate) async fn visible(&self) -> anyhow::Result<&[(Channel, Permissions)]> {
        let read = || async {
            let all = self.store().visible_channels_with_permissions(self.bot());
            let all = all.await?.into_iter();
            anyhow::Ok(all.map(|(channel, bits, _)| (channel, bits)).collect())
        };
        Ok(self.channels.get_or_try_init(read).await?)
    }

    pub(crate) async fn sees(&self, channel: ChannelId) -> anyhow::Result<bool> {
        self.store()
            .has_permission(self.bot(), channel, Permissions::VIEW_CHANNEL)
            .await
    }
}
