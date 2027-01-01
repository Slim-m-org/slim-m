// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Notices another bridge that brings back what the link just carried. It may do so under the
//! same words, or with the author's name put in front of them, and with nothing but files.

use std::collections::HashMap;
use std::sync::Mutex;

use serde_json::Value;
use sha2::{Digest, Sha256};
use slimm_discord::inbound;
use uuid::Uuid;

use super::job::Job;
use crate::admin_alerts::{AlertKind, Notifier};
use crate::arrange::Arrange as _;
use crate::ids::ChannelId;
use crate::store::discord_link::Carried;
use crate::store::{AttachmentSummary, Store, now_ms};

pub(super) const WITHIN_MS: i64 = 2 * 60 * 1000;
/// A name in front of the words is not longer than this.
const NAME_MOST: usize = 120;
/// What comes between a name and the words, in the bridges people use.
const BETWEEN: [&str; 5] = [": ", "> ", "** ", "] ", "\n"];
/// So many are no accident.
const TELL_AT: i64 = 5;

/// What a message says, without who says it.
pub(super) struct Said<'a> {
    text: &'a str,
    /// Files by name and size, stickers by their number.
    things: Vec<(String, i64)>,
}

/// Letters and digits only: every program writes names in its own way.
fn plain(name: &str) -> String {
    let letters = name.chars().filter(|c| c.is_alphanumeric());
    letters.flat_map(char::to_lowercase).collect()
}

fn file(name: &str, size: i64) -> (String, i64) {
    (plain(name.trim_start_matches("SPOILER_")), size)
}

impl<'a> Said<'a> {
    pub fn here(text: &'a str, files: &[AttachmentSummary]) -> Self {
        let files = files.iter().map(|one| file(&one.filename, one.size));
        Self {
            text,
            things: files.collect(),
        }
    }

    pub fn there(value: &'a Value) -> Self {
        let files = inbound::list(&value["attachments"]).iter().map(|one| {
            let name = one["filename"].as_str().unwrap_or("");
            file(name, one["size"].as_i64().unwrap_or(0))
        });
        let stickers = inbound::list(&value["sticker_items"]).iter();
        let stickers = stickers.map(|one| (one["id"].to_string(), 0));
        Self {
            text: value["content"].as_str().unwrap_or(""),
            things: files.chain(stickers).collect(),
        }
    }

    /// `None` for what says nothing, such as a call or a pin.
    fn mark(&self, by: &str, text: &str) -> Option<Vec<u8>> {
        let text = text.trim();
        if text.is_empty() && self.things.is_empty() {
            return None;
        }
        let mut things = self.things.clone();
        things.arrange_by(Ord::cmp);
        let mut hash = Sha256::new();
        hash.update(by);
        hash.update([0]);
        hash.update(text);
        for (name, size) in things {
            hash.update([0]);
            hash.update(name);
            hash.update(size.to_be_bytes());
        }
        Some(hash.finalize().to_vec())
    }

    /// As it was said, and as a bridge would write it that puts one of `names` in front.
    fn marks(&self, names: &[&str]) -> Vec<Vec<u8>> {
        let names = names.iter().map(|name| plain(name));
        let named = names.filter(|name| !name.is_empty());
        let named = named.filter_map(|name| self.mark(&name, self.text));
        let mut marks: Vec<_> = self.mark("", self.text).into_iter().chain(named).collect();
        marks.dedup();
        marks
    }

    /// What this may be a copy of.
    fn guesses(&self) -> Vec<Vec<u8>> {
        let mut guesses: Vec<_> = self.mark("", self.text).into_iter().collect();
        for between in BETWEEN {
            let Some((name, words)) = self.text.split_once(between) else {
                continue;
            };
            let name = plain(name);
            if (1..=NAME_MOST).contains(&name.len()) {
                guesses.extend(self.mark(&name, words));
            }
        }
        // A picture with nothing but a name above it.
        let name = plain(self.text);
        if (1..=NAME_MOST).contains(&name.len()) && !self.things.is_empty() {
            guesses.extend(self.mark(&name, ""));
        }
        guesses
    }
}

/// The message and when it was carried, by channel and hash.
type Latest = HashMap<(ChannelId, Vec<u8>), (Uuid, i64)>;

/// What the link carried lately.
pub(super) struct Echoes(Mutex<Latest>);

impl Echoes {
    pub async fn load(store: &Store) -> anyhow::Result<Self> {
        let known = store.carried_lately(now_ms() - WITHIN_MS).await?;
        let known = known
            .into_iter()
            .map(|one| ((one.channel, one.mark), (one.author, one.at)));
        Ok(Self(Mutex::new(known.collect())))
    }

    /// Keeps the first of the same words, whoever says them after.
    fn keep(
        &self,
        channel: ChannelId,
        by: Uuid,
        (marks, now): (Vec<Vec<u8>>, i64),
    ) -> Vec<Carried> {
        let mut lately = self.0.lock().expect("nothing panics under this lock");
        lately.retain(|_, (_, at)| now - *at < WITHIN_MS);
        let mut new = Vec::new();
        for mark in marks {
            let key = (channel, mark.clone());
            if let std::collections::hash_map::Entry::Vacant(place) = lately.entry(key) {
                place.insert((by, now));
                new.push(Carried {
                    channel,
                    mark,
                    author: by,
                    at: now,
                });
            }
        }
        new
    }

    fn knows(&self, channel: ChannelId, by: Uuid, (said, now): (&Said<'_>, i64)) -> bool {
        let lately = self.0.lock().expect("nothing panics under this lock");
        said.guesses().into_iter().any(|mark| {
            let first = lately.get(&(channel, mark));
            first.is_some_and(|(first, at)| *first != by && now - at < WITHIN_MS)
        })
    }
}

impl Job {
    /// `by` is the author on their own side, and `names` what they are called on either.
    pub async fn carried(
        &self,
        channel: ChannelId,
        by: Uuid,
        (said, names): (&Said<'_>, &[&str]),
    ) -> anyhow::Result<()> {
        let new = self.echoes.keep(channel, by, (said.marks(names), now_ms()));
        match new.is_empty() {
            true => Ok(()),
            false => {
                let since = now_ms() - WITHIN_MS;
                self.state.store.carried_with_discord(&new, since).await
            }
        }
    }

    /// Whether a bot says again what the link just carried for somebody else. It is counted,
    /// and whoever runs the Space hears of it when it happens again and again.
    pub async fn repeats(
        &self,
        channel: ChannelId,
        by: Uuid,
        said: &Said<'_>,
    ) -> anyhow::Result<bool> {
        if !self.echoes.knows(channel, by, (said, now_ms())) {
            return Ok(false);
        }
        let count = self.state.store.count_discord_repeat(self.id).await?;
        if count == TELL_AT || count % 100 == 0 {
            let detail = format!(
                "{count} messages of a bot were not carried because they repeat what Discord sync had just carried. Another bridge seems to connect the same two channels; turn one of them off."
            );
            Notifier::from_state(&self.state)
                .raise(AlertKind::DiscordLink, "another bridge", &detail)
                .await;
        }
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    const ANN: Uuid = Uuid::from_u128(1);
    const BRIDGE: Uuid = Uuid::from_u128(2);
    const HERE: ChannelId = ChannelId(Uuid::from_u128(3));

    fn carried(value: &Value) -> Echoes {
        let echoes = Echoes(Mutex::default());
        let marks = Said::there(value).marks(&["Ann", "Ann (slim-m)"]);
        echoes.keep(HERE, ANN, (marks, 0));
        echoes
    }

    fn is_echo(echoes: &Echoes, value: &Value, by: Uuid, now: i64) -> bool {
        echoes.knows(HERE, by, (&Said::there(value), now))
    }

    #[test]
    fn a_bridge_is_noticed_however_it_names_the_author() {
        let echoes = carried(&json!({ "content": "hi there" }));
        for text in [
            "hi there",
            "**Ann**: hi there",
            "<Ann> hi there",
            "**Ann (slim-m)** hi there",
            "[Ann] hi there",
            "**Ann**\nhi there",
        ] {
            let again = json!({ "content": text });
            assert!(is_echo(&echoes, &again, BRIDGE, 1), "{text}");
        }
        for text in ["hi", "Reminder: hi there", "**Ben**: hi there"] {
            let other = json!({ "content": text });
            assert!(!is_echo(&echoes, &other, BRIDGE, 1), "{text}");
        }
        let same = json!({ "content": "hi there" });
        assert!(!is_echo(&echoes, &same, ANN, 1), "they may say it twice");
        assert!(!is_echo(&echoes, &same, BRIDGE, WITHIN_MS));
    }

    #[test]
    fn files_and_stickers_without_words_are_noticed_too() {
        let picture = |name: &str, size: i64| json!({ "content": "", "attachments": [{ "filename": name, "size": size }] });
        let echoes = carried(&picture("my cat.png", 20));
        assert!(is_echo(&echoes, &picture("my_cat.png", 20), BRIDGE, 1));
        assert!(!is_echo(&echoes, &picture("my_cat.png", 21), BRIDGE, 1));
        let mut named = picture("my_cat.png", 20);
        named["content"] = json!("**Ann**:");
        assert!(is_echo(&echoes, &named, BRIDGE, 1));
        let sticker = json!({ "content": "", "sticker_items": [{ "id": "5" }] });
        assert!(is_echo(&carried(&sticker), &sticker, BRIDGE, 1));
        assert!(!is_echo(&echoes, &json!({ "content": "" }), BRIDGE, 1));
    }
}
