// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The objects behind the ids in a command's options or a menu's values.

use serde_json::Value;
use slimm_discord::attachment::Attachment;
use slimm_discord::command::option;
use slimm_discord::component::{CHANNEL_SELECT, MENTIONABLE_SELECT, ROLE_SELECT, USER_SELECT};
use slimm_discord::ids::Snowflake;
use slimm_discord::interaction::{OptionValue, Resolved};

use super::payload::unless_empty;
use crate::discord::view::View;
use crate::ids::{ChannelId, MessageId, UserId};

pub(super) struct Finder<'a> {
    pub(super) view: &'a View,
    pub(super) channel: ChannelId,
    found: Resolved,
}

impl<'a> Finder<'a> {
    pub(super) fn new(view: &'a View, channel: ChannelId) -> Self {
        Self {
            view,
            channel,
            found: Resolved::default(),
        }
    }

    pub(super) fn done(self) -> Option<Resolved> {
        unless_empty(self.found)
    }

    pub(super) async fn menu(&mut self, kind: u8, values: &[String]) -> anyhow::Result<()> {
        for id in values.iter().filter_map(|value| Snowflake::parse(value)) {
            match kind {
                USER_SELECT => drop(self.user_at(id).await?),
                ROLE_SELECT => drop(self.role_at(id).await?),
                CHANNEL_SELECT => self.channel_at(id).await?,
                MENTIONABLE_SELECT => self.either(id).await?,
                _ => {}
            }
        }
        Ok(())
    }

    pub(super) async fn options(&mut self, options: &[OptionValue]) -> anyhow::Result<()> {
        // A subcommand's options hang one or two levels down; none are deeper.
        let below = |one: &OptionValue| one.options.clone().unwrap_or_default();
        let first: Vec<OptionValue> = options.iter().flat_map(below).collect();
        let second: Vec<OptionValue> = first.iter().flat_map(below).collect();
        for one in options.iter().chain(&first).chain(&second) {
            let id = one
                .value
                .as_ref()
                .and_then(Value::as_str)
                .and_then(Snowflake::parse);
            let Some(id) = id else {
                continue;
            };
            match one.kind {
                option::USER => drop(self.user_at(id).await?),
                option::ROLE => drop(self.role_at(id).await?),
                option::CHANNEL => self.channel_at(id).await?,
                option::MENTIONABLE => self.either(id).await?,
                _ => {}
            }
        }
        Ok(())
    }

    async fn either(&mut self, id: Snowflake) -> anyhow::Result<()> {
        if !self.user_at(id).await? {
            self.role_at(id).await?;
        }
        Ok(())
    }

    async fn user_at(&mut self, id: Snowflake) -> anyhow::Result<bool> {
        let Some(user) = self.view.ids().find_user(id).await? else {
            return Ok(false);
        };
        self.user(user).await?;
        Ok(true)
    }

    pub(super) async fn user(&mut self, user: UserId) -> anyhow::Result<Snowflake> {
        let shown = self.view.user_or_gone(user).await?;
        let id = shown.id;
        if let Some(mut member) = self.view.member(user).await? {
            let store = self.view.store();
            let bits = store.permissions_in_channel(user, self.channel).await?;
            let bits = self
                .view
                .rights_shown(user, bits, Some(self.channel))
                .await?;
            member.permissions = Some(bits.to_string());
            let member = serde_json::to_value(member.without_user())?;
            self.found.members.insert(id.to_string(), member);
        }
        let shown = serde_json::to_value(shown)?;
        self.found.users.insert(id.to_string(), shown);
        Ok(id)
    }

    async fn role_at(&mut self, id: Snowflake) -> anyhow::Result<bool> {
        let Some(role) = self.view.ids().find_role(id).await? else {
            return Ok(false);
        };
        let Some(role) = self
            .view
            .roles()
            .await?
            .iter()
            .find(|known| known.id == role)
        else {
            return Ok(false);
        };
        let shown = serde_json::to_value(self.view.role(role).await?)?;
        self.found.roles.insert(id.to_string(), shown);
        Ok(true)
    }

    pub(super) fn file(&mut self, file: Attachment) -> anyhow::Result<()> {
        let id = file.id.to_string();
        self.found
            .attachments
            .insert(id, serde_json::to_value(file)?);
        Ok(())
    }

    /// Only a channel the bot sees: whoever ran the command may see more than it does.
    async fn channel_at(&mut self, id: Snowflake) -> anyhow::Result<()> {
        if let Some(category) = self.view.category_at(id).await? {
            let bot = self.view.bot();
            let bits = self.view.store().base_permissions(bot).await?;
            let mut shown = serde_json::to_value(self.view.category(&category).await?)?;
            let bits = self.view.rights_shown(bot, bits, None).await?;
            shown["permissions"] = Value::from(bits.to_string());
            self.found.channels.insert(id.to_string(), shown);
            return Ok(());
        }
        let Some(channel) = self.view.ids().find_channel(id).await? else {
            return Ok(());
        };
        if self.view.sees(channel).await?
            && let Some(channel) = self.view.store().channel(channel).await?
        {
            let mut shown = serde_json::to_value(self.view.channel(&channel).await?)?;
            let bot = self.view.bot();
            let store = self.view.store();
            let bits = store.permissions_in_channel(bot, channel.id).await?;
            let bits = self.view.rights_shown(bot, bits, Some(channel.id)).await?;
            shown["permissions"] = Value::from(bits.to_string());
            self.found.channels.insert(id.to_string(), shown);
        }
        Ok(())
    }

    pub(super) async fn message(&mut self, id: MessageId) -> anyhow::Result<Option<Snowflake>> {
        let Some(message) = self.view.any_message(self.channel, id).await? else {
            return Ok(None);
        };
        let number = message.id;
        let shown = serde_json::to_value(message)?;
        self.found.messages.insert(number.to_string(), shown);
        Ok(Some(number))
    }
}
