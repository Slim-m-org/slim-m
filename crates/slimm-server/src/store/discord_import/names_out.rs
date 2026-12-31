// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Takes somebody who was removed out of what others wrote: their number, and the name that
//! stands where they were mentioned. Text that somebody typed stays as it is.

use std::borrow::Cow;

use serde_json::{Map, Value};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_cards::Card;
use uuid::Uuid;

use super::blocks::{LeftOut, discord_ids_of, numbers_out};
use super::mentions::{Found, Who, Words, without};
use super::pages::PlacedMessage;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{DetachedForward, Store};

mod stored_messages;

pub(super) use stored_messages::{Rewrite, change_forward, rewrite_message};

/// The keys under which the texts of a message stay as Discord sent them, where they changed.
pub(crate) const TEXT: &str = "text";
pub(crate) const CARD_TEXTS: &str = "card_texts";
pub(crate) const FORWARDED_TEXT: &str = "forwarded_text";
/// The longest topic, in characters.
pub(crate) const TOPIC_MAX: usize = 256;

/// Whoever was removed, by every number and name they had.
pub(crate) struct Erased {
    ids: Vec<Snowflake>,
    names: Vec<String>,
}

/// The texts of a message in which people can be mentioned.
#[derive(Default)]
struct Texts {
    content: String,
    cards: Vec<Card>,
    forwarded: Option<String>,
}

#[derive(Default)]
struct Changed {
    content: bool,
    cards: bool,
    forwarded: bool,
    /// They are mentioned in a text that is not what was made of it, so where is not known.
    is_lost: bool,
}

impl Texts {
    fn take_out(&mut self, kept: &Map<String, Value>, who: &Who<'_>) -> Changed {
        self.rewrite(kept, &|sent, shown| {
            without(sent, shown, who, Words::Message)
        })
    }

    /// Gives every text that `new` has another one for, by how it was sent and what it is.
    fn rewrite(&mut self, kept: &Map<String, Value>, new: &dyn Fn(&str, &str) -> Found) -> Changed {
        let mut is_lost = false;
        let mut change = |sent: &Value, shown: &mut String| -> bool {
            let sent = sent.as_str().unwrap_or("");
            match new(sent, shown) {
                Found::Named(new) => *shown = new,
                Found::Nothing => return false,
                Found::Lost => {
                    is_lost |= !shown.is_empty();
                    return false;
                }
            }
            true
        };
        let of = |key: &str| kept.get(key).unwrap_or(&Value::Null);
        let mut changed = Changed {
            content: change(of(TEXT), &mut self.content),
            ..Changed::default()
        };
        for (n, card) in self.cards.iter_mut().enumerate() {
            let sent = &of(CARD_TEXTS)[n.to_string()];
            if let Some(text) = &mut card.description {
                changed.cards |= change(&sent["text"], text);
            }
            for (n, field) in card.fields.iter_mut().enumerate() {
                changed.cards |= change(&sent["fields"][n.to_string()], &mut field.value);
            }
        }
        if let Some(text) = &mut self.forwarded {
            changed.forwarded = change(of(FORWARDED_TEXT), text);
        }
        changed.is_lost = is_lost;
        changed
    }
}

impl LeftOut<'_> {
    /// A message without the people who asked to be left out. It may have been put into words
    /// before they did.
    pub fn out_of_message<'m>(
        &self,
        message: &'m PlacedMessage,
    ) -> anyhow::Result<Cow<'m, PlacedMessage>> {
        let Some(extras) = &message.extras else {
            return Ok(Cow::Borrowed(message));
        };
        let Cow::Owned(cleaned) = self.out_of(extras) else {
            return Ok(Cow::Borrowed(message));
        };
        let mut message = message.clone();
        let mut texts = Texts {
            content: std::mem::take(&mut message.content),
            cards: std::mem::take(&mut message.cards),
            forwarded: message.forward.as_ref().map(|f| f.content.clone()),
        };
        let who = Who {
            is: &|id| self.has(id),
            names: &[],
        };
        texts.take_out(&serde_json::from_str(extras)?, &who);
        (message.content, message.cards) = (texts.content, texts.cards);
        if let (Some(forward), Some(content)) = (&mut message.forward, texts.forwarded) {
            forward.content = content;
        }
        message.extras = Some(cleaned);
        Ok(Cow::Owned(message))
    }
}

impl Store {
    pub(crate) async fn erased_person(&self, user: UserId) -> anyhow::Result<Erased> {
        let mut conn = self.pool.acquire().await?;
        let ids = discord_ids_of(&mut conn, user, false).await?;
        let names: Vec<(String, String, String)> = sqlx::query_as(
            "SELECT p.display_name, u.display_name, p.username
               FROM imported_people p JOIN users u ON u.id = p.user_id WHERE p.user_id = ?",
        )
        .bind(user)
        .fetch_all(&mut *conn)
        .await?;
        let names = names.into_iter().flat_map(|(a, b, c)| [a, b, c]).collect();
        Ok(Erased { ids, names })
    }

    /// Takes them out of some copied messages of others, those after `after`. Returns the last
    /// one looked at and what has to be told as edited, or `None` when there are no more.
    pub(crate) async fn forget_mentions(
        &self,
        erased: &Erased,
        after: Option<MessageId>,
    ) -> anyhow::Result<Option<(MessageId, Vec<DetachedForward>)>> {
        let after = after.unwrap_or(MessageId(Uuid::nil()));
        let ids: Vec<String> = erased.ids.iter().map(ToString::to_string).collect();
        let found: Vec<MessageId> = sqlx::query_scalar(
            "SELECT message_id FROM imported_message_extras
              WHERE message_id > ? AND EXISTS (SELECT 1 FROM json_each(?) WHERE instr(body, value) > 0)
              ORDER BY message_id LIMIT 200",
        )
        .bind(after)
        .bind(serde_json::to_string(&ids)?)
        .fetch_all(&self.pool)
        .await?;
        let Some(last) = found.last().copied() else {
            return Ok(None);
        };
        let (mut edited, mut lost) = (Vec::new(), 0);
        let is_them = |id| erased.ids.contains(&id);
        let who = Who {
            is: &is_them,
            names: &erased.names,
        };
        let change = Rewrite {
            text: &|sent, shown| without(sent, shown, &who, Words::Message),
            kept: &|body| numbers_out(body, is_them).into_owned(),
            line: None,
        };
        let mut tx = self.begin_write().await?;
        for id in found {
            lost += u32::from(rewrite_message(&mut tx, id, &change, &mut edited).await?);
        }
        tx.commit().await?;
        if lost > 0 {
            tracing::warn!(
                messages = lost,
                "somebody was removed whose name may still stand in copied messages: their text is not what was made of Discord's"
            );
        }
        Ok(Some((last, edited)))
    }

    /// Takes them out of channels and of what is kept of the server. Returns the channels whose
    /// topic is another one now.
    pub(crate) async fn forget_in_channels(
        &self,
        erased: &Erased,
    ) -> anyhow::Result<Vec<ChannelId>> {
        let is_them = |id| erased.ids.contains(&id);
        let who = Who {
            is: &is_them,
            names: &erased.names,
        };
        let mut changed = Vec::new();
        for id in &erased.ids {
            let mut tx = self.begin_write().await?;
            let found: Vec<(i64, String, Option<ChannelId>, Option<String>)> = sqlx::query_as(
                "SELECT d.snowflake, d.raw, c.id, c.topic
                   FROM discord_channels d LEFT JOIN channels c ON c.id = d.channel_id
                  WHERE instr(d.raw, ?) > 0",
            )
            .bind(id.to_string())
            .fetch_all(&mut *tx)
            .await?;
            for (snowflake, raw, channel, topic) in found {
                let kept: Value = serde_json::from_str(&raw)?;
                let sent = kept["topic"].as_str().unwrap_or("");
                let topic = topic.unwrap_or_default();
                let new = without(sent, &topic, &who, Words::Topic(TOPIC_MAX));
                if let (Some(channel), Found::Named(new)) = (channel, new) {
                    sqlx::query("UPDATE channels SET topic = ? WHERE id = ?")
                        .bind(new)
                        .bind(channel)
                        .execute(&mut *tx)
                        .await?;
                    changed.push(channel);
                }
                sqlx::query("UPDATE discord_channels SET raw = ? WHERE snowflake = ?")
                    .bind(numbers_out(&raw, is_them))
                    .bind(snowflake)
                    .execute(&mut *tx)
                    .await?;
            }
            let objects: Vec<(String, i64, String)> = sqlx::query_as(
                "SELECT kind, snowflake, raw FROM discord_objects WHERE instr(raw, ?) > 0",
            )
            .bind(id.to_string())
            .fetch_all(&mut *tx)
            .await?;
            for (kind, snowflake, raw) in objects {
                sqlx::query("UPDATE discord_objects SET raw = ? WHERE kind = ? AND snowflake = ?")
                    .bind(numbers_out(&raw, is_them))
                    .bind(kind)
                    .bind(snowflake)
                    .execute(&mut *tx)
                    .await?;
            }
            tx.commit().await?;
        }
        Ok(changed)
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;
    use slimm_discord::inbound_cards::Field;

    use super::*;
    use crate::store::discord_import::{WantedForward, person_tag};

    #[test]
    fn a_page_put_into_words_before_somebody_was_removed_is_written_without_them() {
        let (key, id) = ([7; 32], Snowflake(123_456_789_012_345_678));
        let sent = format!("<@{id}> Ann");
        let kept = json!({ "text": sent, "forwarded_text": sent, "card_texts": { "0": { "text": sent, "fields": { "0": sent } } } });
        let shown = "\\@Ann Ann".to_owned();
        let field = Field {
            name: "Ann".to_owned(),
            value: shown.clone(),
            inline: false,
        };
        let message = PlacedMessage {
            content: shown.clone(),
            cards: vec![Card {
                description: Some(shown.clone()),
                fields: vec![field],
                ..Card::default()
            }],
            forward: Some(WantedForward {
                message: Snowflake(1),
                channel: Snowflake(2),
                content: shown.clone(),
                written_ms: 0,
            }),
            extras: Some(kept.to_string()),
            ..PlacedMessage::default()
        };
        let mut left_out = LeftOut {
            key: &key,
            tags: Default::default(),
        };
        let same = left_out.out_of_message(&message).unwrap();
        assert!(matches!(same, Cow::Borrowed(_)));
        left_out.tags.insert(person_tag(&key, id));
        let out = left_out.out_of_message(&message).unwrap();
        let new = "\\@Deleted user Ann";
        assert_eq!(out.content, new);
        assert_eq!(out.cards[0].description.as_deref(), Some(new));
        assert_eq!(out.cards[0].fields[0].value, new);
        assert_eq!(out.forward.as_ref().unwrap().content, new);
        assert!(!out.extras.as_ref().unwrap().contains(&id.to_string()));
    }

    #[test]
    fn only_a_text_that_does_not_fit_counts_as_lost() {
        let kept = json!({ "text": "ask <@1>", "forwarded_text": "ask <@1>" });
        let who = Who {
            is: &|id| id.0 == 1,
            names: &[],
        };
        let texts = |shown: &str| {
            let mut texts = Texts {
                content: shown.to_owned(),
                forwarded: Some(shown.to_owned()),
                ..Texts::default()
            };
            let changed = texts.take_out(kept.as_object().unwrap(), &who);
            (changed.content && changed.forwarded, changed.is_lost)
        };
        assert_eq!(texts("ask \\@Ann"), (true, false));
        assert_eq!(texts("ask \\@Deleted user"), (false, false), "gone already");
        assert_eq!(texts("ask @ann"), (false, false), "a member here");
        assert_eq!(texts(""), (false, false), "edited here");
        assert_eq!(texts("tell \\@Ann"), (false, true));
    }
}
