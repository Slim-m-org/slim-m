// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Custom emoji, and reactions, which are kept here as text.

use slimm_discord::emoji::{Emoji, PartialEmoji};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::View;
use crate::ids::{EmojiId, UserId};
use crate::store::CustomEmoji;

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

    /// Every custom emoji's number and name.
    pub(crate) async fn emoji_names(&self) -> anyhow::Result<Vec<(Snowflake, String)>> {
        let mut names = Vec::new();
        for emoji in self.custom_emoji().await? {
            names.push((self.emoji_id(emoji).await?, emoji.name.clone()));
        }
        Ok(names)
    }

    pub(crate) async fn emoji_object(&self, emoji: &CustomEmoji) -> anyhow::Result<Emoji> {
        let uploader = emoji
            .uploader_id
            .as_deref()
            .and_then(|id| Uuid::parse_str(id).ok());
        let user = match uploader {
            Some(id) => self.user(UserId(id)).await?,
            None => None,
        };
        Ok(Emoji {
            id: self.emoji_id(emoji).await?,
            name: emoji.name.clone(),
            user,
            require_colons: true,
            available: true,
            animated: emoji.animated,
            ..Emoji::default()
        })
    }

    pub(crate) async fn all_emoji(&self) -> anyhow::Result<Vec<Emoji>> {
        let mut all = Vec::new();
        for emoji in self.custom_emoji().await? {
            all.push(self.emoji_object(emoji).await?);
        }
        Ok(all)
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
                &*emoji.name,
                emoji.animated,
            )),
            None => Ok(PartialEmoji::unicode(name.unwrap_or(key))),
        }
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
