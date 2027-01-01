// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Custom emoji, and reactions, which are kept here as text.

use std::collections::HashMap;

use slimm_discord::emoji::{Emoji, PartialEmoji};
use slimm_discord::ids::Snowflake;
use slimm_discord::text::NamedEmoji;
use slimm_discord::user::User;
use uuid::Uuid;

use super::View;
use crate::ids::{EmojiId, UserId};
use crate::store::CustomEmoji;

/// What a bot knows an emoji by: its own name for one of its own, or of another bot's.
pub(super) fn shown_name(emoji: &CustomEmoji) -> &str {
    let own = emoji.bot.as_ref().map(|bot| bot.name.as_str());
    own.unwrap_or(&emoji.name)
}

/// The stored key a bot's reaction becomes: a custom emoji goes by its name.
pub(crate) fn native_reaction(
    emoji: &PartialEmoji,
    known: &[(Snowflake, String)],
) -> Option<String> {
    match emoji.id {
        Some(id) => known
            .iter()
            .find(|(known, _)| *known == id)
            .map(|(_, name)| format!(":{name}:")),
        None => emoji.name.clone().filter(|name| !name.is_empty()),
    }
}

impl View {
    pub(crate) async fn emoji_id(&self, emoji: &CustomEmoji) -> anyhow::Result<Snowflake> {
        self.ids().emoji(EmojiId(Uuid::parse_str(&emoji.id)?)).await
    }

    /// The number and stored name of every custom emoji this bot may write with: the Space's and
    /// its own.
    pub(crate) async fn usable_emoji(&self) -> anyhow::Result<Vec<(Snowflake, String)>> {
        let bot = self.bot();
        let is_usable = |one: &&CustomEmoji| one.bot.as_ref().is_none_or(|of| of.bot_id == bot);
        self.numbered(self.custom_emoji().await?.iter().filter(is_usable))
            .await
    }

    /// Of other bots too, for a reaction that may already stand on a message.
    pub(crate) async fn every_emoji(&self) -> anyhow::Result<Vec<(Snowflake, String)>> {
        self.numbered(self.custom_emoji().await?.iter()).await
    }

    async fn numbered(
        &self,
        emoji: impl Iterator<Item = &CustomEmoji>,
    ) -> anyhow::Result<Vec<(Snowflake, String)>> {
        let mut names = Vec::new();
        for emoji in emoji {
            names.push((self.emoji_id(emoji).await?, emoji.name.clone()));
        }
        Ok(names)
    }

    async fn uploader(&self, emoji: &CustomEmoji) -> anyhow::Result<Option<User>> {
        let uploader = emoji
            .uploader_id
            .as_deref()
            .and_then(|id| Uuid::parse_str(id).ok());
        match uploader {
            Some(id) => self.user(UserId(id)).await,
            None => Ok(None),
        }
    }

    async fn emoji_by(&self, emoji: &CustomEmoji, user: Option<User>) -> anyhow::Result<Emoji> {
        Ok(Emoji {
            id: self.emoji_id(emoji).await?,
            name: shown_name(emoji).to_owned(),
            user,
            require_colons: true,
            available: true,
            animated: emoji.animated,
            ..Emoji::default()
        })
    }

    /// The emoji of the server, as everybody may use them.
    pub(crate) async fn all_emoji(&self) -> anyhow::Result<Vec<Emoji>> {
        self.emoji_of(None).await
    }

    /// Those of this bot's own application.
    pub(crate) async fn own_emoji(&self) -> anyhow::Result<Vec<Emoji>> {
        self.emoji_of(Some(self.bot())).await
    }

    async fn emoji_of(&self, bot: Option<UserId>) -> anyhow::Result<Vec<Emoji>> {
        let mut found = Vec::new();
        // Thousands of emoji share a few uploaders.
        let mut uploaders = HashMap::new();
        for emoji in self.custom_emoji().await? {
            if emoji.bot.as_ref().map(|of| of.bot_id) != bot {
                continue;
            }
            let user = match uploaders.get(&emoji.uploader_id) {
                Some(user) => Option::clone(user),
                None => {
                    let user = self.uploader(emoji).await?;
                    uploaders.insert(emoji.uploader_id.clone(), user.clone());
                    user
                }
            };
            found.push(self.emoji_by(emoji, user).await?);
        }
        Ok(found)
    }

    /// A stored reaction key as Discord names it. An emoji deleted since keeps only its name.
    pub(crate) async fn reaction_emoji(&self, key: &str) -> anyhow::Result<PartialEmoji> {
        let name = key
            .strip_prefix(':')
            .and_then(|rest| rest.strip_suffix(':'));
        if name.is_none() && Uuid::parse_str(key).is_err() {
            return Ok(PartialEmoji::unicode(key));
        }
        let custom = self.custom_emoji().await?;
        let found = custom
            .iter()
            .find(|e| Some(e.name.as_str()) == name || e.id == key);
        match found {
            Some(emoji) => Ok(PartialEmoji::custom(
                self.emoji_id(emoji).await?,
                shown_name(emoji),
                emoji.animated,
            )),
            None => {
                let name = name.unwrap_or(key);
                let copied = self.emoji_from_elsewhere([name]).await?.into_iter().next();
                Ok(match copied {
                    Some((_, emoji)) => PartialEmoji::custom(emoji.id, &emoji.name, emoji.animated),
                    None => PartialEmoji::unicode(name),
                })
            }
        }
    }

    /// Those of `names` that came with copied messages, as Discord knows them.
    pub(crate) async fn emoji_from_elsewhere<'a>(
        &self,
        names: impl IntoIterator<Item = &'a str>,
    ) -> anyhow::Result<Vec<(String, NamedEmoji)>> {
        let names: Vec<&str> = names.into_iter().collect();
        let found = self.store().copied_emoji_named(&names).await?.into_iter();
        Ok(found
            .map(|emoji| {
                let known = NamedEmoji {
                    id: Snowflake(emoji.snowflake as u64),
                    name: emoji.sent_name,
                    animated: emoji.animated,
                };
                (emoji.name, known)
            })
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_custom_reaction_goes_by_its_name_here() {
        let known = [(Snowflake(7), "blob".to_owned())];
        let react = |text| native_reaction(&PartialEmoji::parse_path(text), &known);
        assert_eq!(react("anything:7").as_deref(), Some(":blob:"));
        assert_eq!(react("gone:8"), None);
        assert_eq!(react("\u{1f44d}").as_deref(), Some("\u{1f44d}"));
    }
}
