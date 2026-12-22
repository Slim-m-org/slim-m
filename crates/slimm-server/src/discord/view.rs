// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one bot sees, as Discord's objects.
//!
//! A `View` lives as long as one request or one event and remembers what it read
//! in between, so nothing in it can grow old. Everything about people and
//! messages comes from the native routes, asked as this bot.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, PoisonError};

use slimm_discord::ids::Snowflake;
use tokio::sync::OnceCell;
use uuid::Uuid;

use super::Discord;
use super::ids::Ids;
use super::native::Native;
use super::native::dto::Person;
use super::origin::Origin;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{Channel, CustomEmoji, Role, Store, VoiceSilence};

mod channels;
mod components;
mod embeds;
mod emoji;
mod guild;
mod messages;
mod people;
mod polls;
mod presences;
mod private;
mod roles;
mod voice;

pub(crate) use embeds::embed as wire_embed;
pub(crate) use emoji::native_reaction;
pub(crate) use people::picture_hash;
pub(crate) use roles::nearest_color;

pub(crate) struct View {
    pub(crate) discord: Discord,
    /// Free of charge: what is looked up here, the bot did not ask for.
    native: Native,
    pub(crate) origin: Origin,
    guild_id: OnceCell<Snowflake>,
    roles: OnceCell<Vec<Role>>,
    emoji: OnceCell<Vec<CustomEmoji>>,
    channels: OnceCell<Vec<(Channel, Permissions)>>,
    people: Mutex<HashMap<Uuid, Option<Arc<Person>>>>,
    silences: OnceCell<HashMap<UserId, VoiceSilence>>,
}

impl View {
    pub(crate) fn new(discord: Discord, native: &Native, origin: Origin) -> Self {
        Self {
            discord,
            native: native.lookup(),
            origin,
            guild_id: OnceCell::new(),
            roles: OnceCell::new(),
            emoji: OnceCell::new(),
            channels: OnceCell::new(),
            people: Mutex::default(),
            silences: OnceCell::new(),
        }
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
        self.guild_id
            .get_or_try_init(|| self.ids().guild())
            .await
            .copied()
    }

    pub(crate) async fn roles(&self) -> anyhow::Result<&[Role]> {
        let roles = self.roles.get_or_try_init(|| self.store().list_roles());
        Ok(roles.await?)
    }

    pub(crate) async fn custom_emoji(&self) -> anyhow::Result<&[CustomEmoji]> {
        let emoji = self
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

    fn known_people(&self) -> std::sync::MutexGuard<'_, HashMap<Uuid, Option<Arc<Person>>>> {
        self.people.lock().unwrap_or_else(PoisonError::into_inner)
    }
}
