// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom the mentions in copied messages mean, worked out when one is read: what Discord sent is
//! kept beside the message, and who is behind a number can change every day.

use std::collections::{BTreeSet, HashMap};
use std::ops::Range;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::text::{DiscordToken, scan_discord};
use sqlx::{QueryBuilder, Row, Sqlite};
use uuid::Uuid;

use super::lost::split_lost;
use super::mentions::meant;
use super::names_out::{CARD_TEXTS, FORWARDED_TEXT, TEXT};
use super::{from_column, to_column};
use crate::ids::MessageId;
use crate::store::{Embed, ForwardSummary, MAX_IDS_PER_QUERY, Store};

/// A piece of a text that means a person, who may be called something else by now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CopiedMention {
    pub user_id: Uuid,
    /// Where it begins, in UTF-16 units.
    pub start: usize,
    /// What stands there.
    pub text: String,
}

impl CopiedMention {
    /// Roughly what `all` add to an answer, in bytes.
    pub fn wire_cost(all: &[Self]) -> usize {
        all.iter().map(|one| one.text.len() + 80).sum()
    }
}

/// A text as it is shown, and as Discord had sent it.
struct Pair {
    sent: String,
    shown: String,
}

/// Somebody with an account here, and what a text may call them.
#[derive(Default)]
struct Person {
    account: Option<Uuid>,
    names: Vec<String>,
}

impl Store {
    /// Whether any message came from elsewhere with something kept beside it.
    pub(crate) async fn keeps_copied_texts(&self) -> sqlx::Result<bool> {
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM imported_message_extras)")
            .fetch_one(&self.pool)
            .await
    }

    /// Whom the text of each message means. Only messages that mention somebody are in it.
    pub async fn mentions_in_messages(
        &self,
        ids: &[MessageId],
    ) -> anyhow::Result<HashMap<MessageId, Vec<CopiedMention>>> {
        let mut at = Vec::new();
        let mut pairs = Vec::new();
        for chunk in ids.chunks(MAX_IDS_PER_QUERY) {
            // Whoever edited one here wrote every word of it.
            let mut query = QueryBuilder::new(
                "SELECT m.id, m.content, e.body
                   FROM imported_message_extras e JOIN messages m ON m.id = e.message_id
                  WHERE m.deleted_at IS NULL AND instr(e.body, '<@') > 0
                    AND NOT EXISTS (SELECT 1 FROM message_edits d WHERE d.message_id = m.id) AND e.message_id IN (",
            );
            push_ids(&mut query, chunk);
            for row in query.build().fetch_all(&self.pool).await? {
                let kept: Value = serde_json::from_str(row.try_get("body")?)?;
                let (Some(kept), content) = (kept.as_object(), row.try_get("content")?) else {
                    continue;
                };
                if let Some(sent) = kept.get(TEXT).and_then(Value::as_str) {
                    at.push(row.try_get("id")?);
                    pairs.push(Pair {
                        sent: sent.to_owned(),
                        shown: split_lost(content, kept).0.to_owned(),
                    });
                }
            }
        }
        let found = self.whom(&pairs).await?;
        let all = at.into_iter().zip(found);
        Ok(all.filter(|(_, found)| !found.is_empty()).collect())
    }

    /// Fills in whom each forward means. One made here says what a copied message said, for as
    /// long as that one still says it, whatever stands on the lines below its words.
    pub(in crate::store) async fn mentions_in_forwards(
        &self,
        forwards: &mut [(MessageId, ForwardSummary)],
    ) -> anyhow::Result<()> {
        if forwards.is_empty() {
            return Ok(());
        }
        let ids: Vec<MessageId> = forwards.iter().map(|(id, _)| *id).collect();
        // Without words of an original, all of the forward is what was sent.
        type Sent = (String, Option<String>);
        let mut sent: HashMap<MessageId, Sent> = HashMap::new();
        for chunk in ids.chunks(MAX_IDS_PER_QUERY / 2) {
            let mut query = QueryBuilder::new("SELECT e.message_id, e.body ->> '$.");
            query.push(FORWARDED_TEXT).push(
                "' AS sent, NULL AS content, NULL AS body FROM imported_message_extras e
                  WHERE instr(e.body, '<@') > 0 AND e.message_id IN (",
            );
            push_ids(&mut query, chunk);
            query.push(" UNION ALL SELECT f.message_id, e.body ->> '$.").push(TEXT).push(
                "', m.content, e.body FROM message_forwards f
                   JOIN imported_message_extras e ON e.message_id = f.origin_message_id
                   JOIN messages m ON m.id = f.origin_message_id
                  WHERE instr(e.body, '<@') > 0
                    AND NOT EXISTS (SELECT 1 FROM message_edits d WHERE d.message_id = m.id) AND f.message_id IN (",
            );
            push_ids(&mut query, chunk);
            type Row = (MessageId, Option<String>, Option<String>, Option<String>);
            let rows: Vec<Row> = query.build_query_as().fetch_all(&self.pool).await?;
            for (id, text, content, kept) in rows {
                let words = match content.zip(kept) {
                    Some((content, kept)) => {
                        let kept: Map<String, Value> = serde_json::from_str(&kept)?;
                        Some(split_lost(&content, &kept).0.to_owned())
                    }
                    None => None,
                };
                // Its own words come first.
                if let Some(text) = text {
                    sent.entry(id).or_insert((text, words));
                }
            }
        }
        let mut places = Vec::new();
        let mut pairs = Vec::new();
        for (id, forward) in forwards {
            let Some((sent, words)) = sent.remove(id) else {
                continue;
            };
            let all = &forward.origin.content;
            let shown = words.unwrap_or_else(|| all.clone());
            // Below them stand a poll and the note about files, as they were when it was passed on.
            let below = all.strip_prefix(shown.as_str());
            if below.is_some_and(|below| below.is_empty() || below.starts_with('\n')) {
                pairs.push(Pair { sent, shown });
                places.push(&mut forward.mentions);
            }
        }
        for (place, found) in places.into_iter().zip(self.whom(&pairs).await?) {
            *place = found;
        }
        Ok(())
    }

    /// Fills in whom the cards of messages mean.
    pub(in crate::store) async fn mentions_in_cards(
        &self,
        cards: &mut [(MessageId, Vec<Embed>)],
    ) -> anyhow::Result<()> {
        if cards.is_empty() {
            return Ok(());
        }
        let ids: Vec<MessageId> = cards.iter().map(|(id, _)| *id).collect();
        let mut sent: HashMap<MessageId, Value> = HashMap::new();
        for chunk in ids.chunks(MAX_IDS_PER_QUERY) {
            let mut query = QueryBuilder::new(
                "SELECT message_id, body FROM imported_message_extras
                  WHERE instr(body, '<@') > 0 AND message_id IN (",
            );
            push_ids(&mut query, chunk);
            let rows: Vec<(MessageId, String)> =
                query.build_query_as().fetch_all(&self.pool).await?;
            for (id, body) in rows {
                let mut kept: Value = serde_json::from_str(&body)?;
                sent.insert(id, kept[CARD_TEXTS].take());
            }
        }
        let mut places = Vec::new();
        let mut pairs = Vec::new();
        for (id, cards) in cards {
            let Some(sent) = sent.get(id) else {
                continue;
            };
            for (n, card) in cards.iter_mut().enumerate() {
                let sent = &sent[n.to_string()];
                if let (Some(sent), Some(shown)) = (sent["text"].as_str(), &card.description) {
                    pairs.push(Pair {
                        sent: sent.to_owned(),
                        shown: shown.clone(),
                    });
                    places.push(&mut card.mentions);
                }
                for (n, field) in card.fields.iter_mut().enumerate() {
                    if let Some(sent) = sent["fields"][n.to_string()].as_str() {
                        pairs.push(Pair {
                            sent: sent.to_owned(),
                            shown: field.value.clone(),
                        });
                        places.push(&mut field.mentions);
                    }
                }
            }
        }
        for (place, found) in places.into_iter().zip(self.whom(&pairs).await?) {
            *place = found;
        }
        Ok(())
    }

    /// Whom each text means, in the order the texts have.
    async fn whom(&self, pairs: &[Pair]) -> anyhow::Result<Vec<Vec<CopiedMention>>> {
        let numbers: BTreeSet<Snowflake> =
            pairs.iter().flat_map(|pair| named(&pair.sent)).collect();
        // Nobody has the number 0, which stands where somebody was taken out.
        let people = match numbers.iter().any(|id| id.0 != 0) {
            true => self.people_of(&numbers).await?,
            false => HashMap::new(),
        };
        if people.values().all(|person| person.account.is_none()) {
            return Ok(pairs.iter().map(|_| Vec::new()).collect());
        }
        let names = |id| people.get(&id).map_or(&[][..], |person| &person.names);
        let account = |id| people.get(&id).and_then(|person| person.account);
        Ok(pairs
            .iter()
            .map(|Pair { sent, shown }| {
                let is_known = named(sent).any(|id| account(id).is_some());
                let all = if is_known {
                    meant(sent, shown, &names)
                } else {
                    Vec::new()
                };
                let found = all
                    .into_iter()
                    .filter_map(|(id, at)| Some((account(id)?, at)));
                in_units(shown, found)
            })
            .collect())
    }

    /// Everybody behind these numbers. While nobody has a number, the account that stood for it
    /// does: somebody took their link back, and no copy came by since. While the names of copied
    /// people are hidden they have no account here, or a text would say whose it is.
    async fn people_of(
        &self,
        numbers: &BTreeSet<Snowflake>,
    ) -> anyhow::Result<HashMap<Snowflake, Person>> {
        let key = self.discord_key().await?;
        let columns: Vec<i64> = numbers.iter().map(|id| to_column(*id)).collect();
        let columns = serde_json::to_string(&columns)?;
        let known: Vec<(i64, Uuid, Option<String>)> = sqlx::query_as(
            "SELECT p.snowflake, p.user_id, p.display_name FROM json_each(?1) j
               JOIN imported_people p ON p.snowflake = j.value
             UNION ALL
             SELECT CAST(external_id AS INTEGER), user_id, NULL FROM discord_people
              WHERE external_id IN (SELECT CAST(value AS TEXT) FROM json_each(?1))",
        )
        .bind(&columns)
        .fetch_all(&self.pool)
        .await?;
        let mut people: HashMap<Snowflake, Person> = HashMap::new();
        for id in numbers {
            let person = people.entry(*id).or_default();
            person.account = Some(id.imported_uuid(Kind::User, &key));
        }
        // A member comes after the copy of them, and is who counts.
        for (id, user, name) in known {
            let person = people.entry(from_column(id)).or_default();
            person.account = Some(user);
            person.names.extend(name);
        }
        let stood_for = numbers.iter().map(|id| id.imported_uuid(Kind::User, &key));
        let accounts: BTreeSet<Uuid> = people
            .values()
            .filter_map(|p| p.account)
            .chain(stood_for)
            .collect();
        let accounts: Vec<String> = accounts.iter().map(|id| id.simple().to_string()).collect();
        let accounts: HashMap<Uuid, (String, String, bool)> = sqlx::query_as(
            "SELECT u.id, u.username, u.display_name,
                    u.is_webhook = 1 AND NOT EXISTS (SELECT 1 FROM imported_people p
                                 WHERE p.user_id = u.id AND (p.is_bot = 1 OR p.is_webhook = 1))
               FROM users u WHERE u.deleted_at IS NULL
                AND u.id IN (SELECT unhex(value) FROM json_each(?))",
        )
        .bind(serde_json::to_string(&accounts)?)
        .fetch_all(&self.pool)
        .await?
        .into_iter()
        .map(|(id, username, name, is_copied)| (id, (username, name, is_copied)))
        .collect();
        let names_shown = self.imported_names_shown().await?;
        for (id, person) in &mut people {
            let stood_for = Some(id.imported_uuid(Kind::User, &key));
            for (username, name, _) in [person.account, stood_for]
                .iter()
                .flatten()
                .filter_map(|id| accounts.get(id))
            {
                person.names.extend([username.clone(), name.clone()]);
            }
            person.account = person.account.filter(|id| {
                let account = accounts.get(id);
                account.is_some_and(|(_, _, is_copied)| names_shown || !is_copied)
            });
        }
        Ok(people)
    }
}

fn push_ids(query: &mut QueryBuilder<Sqlite>, ids: &[MessageId]) {
    let mut separated = query.separated(", ");
    for id in ids {
        separated.push_bind(*id);
    }
    query.push(")");
}

/// The numbers of whoever a text mentions, as it was sent.
fn named(sent: &str) -> impl Iterator<Item = Snowflake> {
    let tokens = scan_discord(sent).into_iter();
    tokens.filter_map(|(_, token)| match token {
        DiscordToken::User(id) => Some(id),
        _ => None,
    })
}

/// Places in a text the way every client counts them.
fn in_units(shown: &str, found: impl Iterator<Item = (Uuid, Range<usize>)>) -> Vec<CopiedMention> {
    let (mut read, mut units) = (0, 0);
    let mut out = Vec::new();
    for (user_id, at) in found {
        units += shown[read..at.start].encode_utf16().count();
        read = at.start;
        out.push(CopiedMention {
            user_id,
            start: units,
            text: shown[at].to_owned(),
        });
    }
    out
}
