// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Discord should have of a message here: its words, cards, files and whom it may ping.

use std::sync::atomic::Ordering;

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::text::to_discord;

use super::Trouble;
use super::job::Job;
use super::text;
use super::world::World;
use crate::discord::view::embeds::embed;
use crate::ids::{MessageId, UserId};
use crate::store::discord_link::{LinkedChannel, Writer};
use crate::store::{AttachmentSummary, Message, Poll, now_ms};

const EMBEDS_MOST: usize = 10;
const EMBED_TEXT_MOST: usize = 6000;
const FILES_MOST: usize = 10;
/// Everything of one message together, which this server holds in memory while it is sent.
const FILES_SIZE_MOST: u64 = 25 * 1024 * 1024;
/// What a server without boosts takes.
const FILE_ALWAYS: u64 = 10 * 1024 * 1024;

pub(super) struct Part {
    pub content: String,
    /// Of what Discord gets, to tell whether anything changed.
    pub hash: Vec<u8>,
}

pub(super) struct Letter {
    pub name: String,
    pub picture: Option<String>,
    pub parts: Vec<Part>,
    /// These go with the first part. `None` where only words and files go.
    pub embeds: Option<Vec<Value>>,
    pub poll: Option<Value>,
    pub files: Vec<AttachmentSummary>,
    /// Also those Discord does not take.
    pub all_files: Vec<AttachmentSummary>,
    pub pings: Value,
    /// What a post in a forum is called.
    pub title: String,
}

impl Letter {
    /// A call, a canvas and the like are nothing Discord could show.
    pub fn is_empty(&self) -> bool {
        let has_words = self.parts.iter().any(|part| !part.content.is_empty());
        !has_words
            && self.embeds.iter().all(Vec::is_empty)
            && self.poll.is_none()
            && self.files.is_empty()
    }

    /// The request for one part, without its files.
    pub fn body(&self, part: usize) -> Value {
        let mut body = self.edit(part);
        body["username"] = json!(self.name);
        if let Some(picture) = &self.picture {
            body["avatar_url"] = json!(picture);
        }
        if let (0, Some(poll)) = (part, &self.poll) {
            body["poll"] = poll.clone();
        }
        body
    }

    /// What an edit may change.
    pub fn edit(&self, part: usize) -> Value {
        let mut body = json!({
            "content": self.parts[part].content,
            "allowed_mentions": self.pings,
        });
        if let (0, Some(embeds)) = (part, &self.embeds) {
            body["embeds"] = json!(embeds);
        }
        body
    }
}

impl Job {
    /// Discord refused these files for their size: next time only what it takes from everybody
    /// goes, and after that none.
    pub fn takes_less(&self, files: &[AttachmentSummary]) {
        let largest = files.iter().map(|file| file.size.max(0) as u64).max();
        let most = match largest.unwrap_or(0) > FILE_ALWAYS {
            true => FILE_ALWAYS,
            false => 0,
        };
        self.file_most.fetch_min(most, Ordering::Relaxed);
    }

    fn picture(
        &self,
        key: &[u8; 32],
        (number, user): (Snowflake, UserId),
        at: i64,
    ) -> Option<String> {
        let address = self.address.as_deref()?;
        let hash = crate::discord::view::picture_hash(key, "avatar", user.0, at);
        Some(format!("{address}/cdn/avatars/{number}/{hash}.png"))
    }

    /// The name and picture a message goes out with.
    async fn shown_as(
        &self,
        message: &Message,
        (author, writer): (UserId, &Writer),
    ) -> anyhow::Result<(String, Option<String>)> {
        let store = &self.state.store;
        // A name chosen here could be that of anybody there, so only their name there goes without a sign.
        let name_there = writer.name_there.as_deref().filter(|name| !name.is_empty());
        if let (Some(id), Some(name), true) = (writer.discord, name_there, writer.is_there) {
            let hash = writer.picture_there.as_ref();
            let picture = hash.map(|hash| format!("{}/avatars/{id}/{hash}.png?size=128", self.cdn));
            return Ok((text::name_there(name), picture));
        }
        let hooked = store.webhook_usernames_for_messages(&[message.id]).await?;
        let name = hooked.get(&message.id).unwrap_or(&writer.name);
        let picture = match writer.picture {
            Some(at) => {
                let number = store.discord_number(Kind::User, author.0).await?;
                self.picture(self.hand.key(), (number, author), at)
            }
            None => None,
        };
        Ok((text::name_from_here(name), picture))
    }

    /// The line above a reply, because a webhook cannot reply, and whether it says who wrote the
    /// message that was answered.
    async fn reply_line(
        &self,
        channel: &LinkedChannel,
        (message, parent): (&Message, MessageId),
        pinged: Option<Snowflake>,
    ) -> Result<(String, bool), Trouble> {
        const GONE: &str = "-# Reply to a deleted message\n";
        const NOT_THERE: &str = "-# Reply to a message that is only in the Space\n";
        let store = &self.state.store;
        debug_assert_eq!(message.reply_to_id, Some(parent));
        let Some(parent) = store.message(parent).await? else {
            return Ok((GONE.to_owned(), false));
        };
        // Nothing of what never went there may appear in an answer, also not who wrote it.
        let (there, is_same) = match self.number_of(parent.id) {
            Some(there) => (there, true),
            None => {
                let pairs = store.discord_pairs(parent.id).await?;
                let first = pairs.first().filter(|pair| pair.is_there());
                let Some((first, there)) = first.and_then(|p| Some((p, p.snowflake?))) else {
                    return Ok((NOT_THERE.to_owned(), false));
                };
                (there, first.sent.is_some())
            }
        };
        let name = parent.author_display_name.as_deref().unwrap_or("somebody");
        let name = match pinged {
            Some(id) => format!("<@{id}>"),
            None => format!("**{}**", escaped(&text::excerpt(name))),
        };
        let names = self.names(&[&parent.content]).await?;
        // The link leads to the old words when the new ones could not go there.
        let words = match is_same {
            true => format!(
                ": {}",
                to_discord(&text::excerpt(&parent.content), &names.discord)
            ),
            false => String::new(),
        };
        let place = channel.snowflake.map(|channel| {
            let guild = self.guild();
            format!("[Reply to](https://discord.com/channels/{guild}/{channel}/{there})")
        });
        let place = place.unwrap_or_else(|| "Reply to".to_owned());
        Ok((format!("-# {place} {name}{words}\n"), true))
    }

    /// Whom an answer to this message calls on Discord: whoever wrote it, unless that is its own
    /// author or somebody who blocked them.
    async fn answered(
        &self,
        parent: MessageId,
        author: UserId,
    ) -> anyhow::Result<Option<Snowflake>> {
        let store = &self.state.store;
        let parent = store.message(parent).await?;
        let Some(asked) = parent.and_then(|parent| parent.author_id) else {
            return Ok(None);
        };
        if asked == author || store.has_blocked(asked, author).await? {
            return Ok(None);
        }
        store.discord_number_of_author(asked).await
    }

    pub async fn letter(
        &self,
        channel: &LinkedChannel,
        message: &Message,
        (author, writer): (UserId, &Writer),
    ) -> Result<Letter, Trouble> {
        let store = &self.state.store;
        let ids = [message.id];
        let forwarded = store.forwards_for_messages(&ids).await?.into_iter().next();
        let poll = store.poll_for_message(message.id, author).await?;
        let embeds = store.embeds_for_messages(&ids).await?.into_iter().next();
        let files = store
            .attachments_for_messages(&ids)
            .await?
            .into_iter()
            .next();
        let files = files.map_or_else(Vec::new, |(_, files)| files);

        let quoted = forwarded
            .as_ref()
            .map_or("", |(_, f)| f.origin.content.as_str());
        let names = self.names(&[&message.content, quoted]).await?;
        let mut words = String::new();
        let mut reply_ping = None;
        if let Some(parent) = message.reply_to_id {
            if !self.carries_all {
                if store.does_answer_ping(message.id).await? {
                    reply_ping = self.answered(parent, author).await?;
                }
            } else if let Some(user) = store.reply_pinged(message.id).await? {
                let known = names.members.iter().find(|(_, member)| *member == user);
                reply_ping = known.map(|(there, _)| *there);
            }
            let line = self.reply_line(channel, (message, parent), reply_ping);
            let (line, is_named) = line.await?;
            words += &line;
            // Nobody is woken by an answer that cannot say to what.
            reply_ping = reply_ping.filter(|_| is_named);
        }
        words += &to_discord(&message.content, &names.discord);
        if let Some((_, from)) = &forwarded {
            words += "\n-# Forwarded\n";
            let quoted = match from.removed {
                true => "the original was deleted".to_owned(),
                false => to_discord(&from.origin.content, &names.discord),
            };
            words.extend(quoted.lines().map(|line| format!("> {line}\n")));
        }
        let poll_there = poll.as_ref().and_then(poll_for_discord);
        if let (Some(poll), None) = (&poll, &poll_there) {
            words += &poll_as_text(poll);
        }
        let all_files = files.clone();
        let (files, left_out) = self.choose(files);
        for file in left_out {
            let mib = file.size as f64 / (1024.0 * 1024.0);
            let name = escaped(&file.filename);
            words += &format!("\n-# {name} ({mib:.1} MB) is too large to be sent to Discord");
        }

        let embeds: Vec<Value> = embeds
            .map_or_else(Vec::new, |(_, embeds)| embeds)
            .into_iter()
            .take(EMBEDS_MOST)
            .map(|stored| sendable(json!(embed(stored))))
            .collect();
        let embeds = fitting(embeds);
        let title = match words.trim() {
            "" => "A new post".to_owned(),
            words => text::excerpt(words),
        };
        let about_first = json!([embeds, files.iter().map(|f| &f.id).collect::<Vec<_>>()]);
        let parts = text::parts(&words).into_iter().enumerate();
        let parts = parts
            .map(|(n, content)| {
                let mut hash = Sha256::new();
                hash.update(content.as_bytes());
                if n == 0 {
                    hash.update(about_first.to_string().as_bytes());
                }
                Part {
                    content,
                    hash: hash.finalize().to_vec(),
                }
            })
            .collect();
        let pings = self
            .pings(channel, message, (author, writer), (&names, reply_ping))
            .await?;
        let (name, picture) = self.shown_as(message, (author, writer)).await?;
        Ok(Letter {
            name,
            picture,
            parts,
            embeds: self.carries_all.then_some(embeds),
            poll: poll_there,
            files,
            all_files,
            pings,
            title,
        })
    }

    /// Files that Discord takes, and those it does not.
    fn choose(
        &self,
        files: Vec<AttachmentSummary>,
    ) -> (Vec<AttachmentSummary>, Vec<AttachmentSummary>) {
        let most = self.world(World::file_limit);
        let most = most.min(self.file_most.load(Ordering::Relaxed));
        let (mut count, mut size) = (0, 0);
        files.into_iter().partition(|file| {
            let of_this = file.size.max(0) as u64;
            let fits = of_this <= most && count < FILES_MOST && size + of_this <= FILES_SIZE_MOST;
            if fits {
                count += 1;
                size += of_this;
            }
            fits
        })
    }
}

/// A name in the middle of a line that must not begin markup or a mention.
fn escaped(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    for c in name.chars() {
        if matches!(
            c,
            '*' | '_' | '~' | '`' | '|' | '[' | ']' | '<' | '\\' | '@'
        ) {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// Pictures Discord cannot fetch would make it refuse the whole message.
fn sendable(mut embed: Value) -> Value {
    for part in ["image", "thumbnail"] {
        let url = embed[part]["url"].as_str();
        if !url.is_some_and(|url| url.starts_with("https://")) {
            embed.as_object_mut().map(|embed| embed.remove(part));
        }
    }
    embed
}

fn text_of(value: &Value) -> usize {
    match value {
        Value::String(text) => text.encode_utf16().count(),
        Value::Array(list) => list.iter().map(text_of).sum(),
        Value::Object(fields) => fields.values().map(text_of).sum(),
        _ => 0,
    }
}

/// As many cards as Discord takes in one message.
fn fitting(embeds: Vec<Value>) -> Vec<Value> {
    let mut size = 0;
    let fits = |embed: &Value| {
        size += text_of(embed);
        size <= EMBED_TEXT_MOST
    };
    embeds.into_iter().take_while(fits).collect()
}

/// A poll in Discord's own form, where it fits into that.
fn poll_for_discord(poll: &Poll) -> Option<Value> {
    const HOUR: i64 = 60 * 60 * 1000;
    const HOURS_MOST: i64 = 32 * 24;
    let hours = match poll.close_at {
        Some(at) => (at - now_ms() + HOUR - 1) / HOUR,
        None => HOURS_MOST,
    };
    let fits = |text: &str, most: usize| text.encode_utf16().count() <= most;
    let is_fitting = !poll.ranked
        && (1..=HOURS_MOST).contains(&hours)
        && fits(&poll.question, 300)
        && poll.options.len() <= 10
        && poll.options.iter().all(|option| fits(&option.label, 55));
    is_fitting.then(|| {
        let answers = poll.options.iter();
        let answers = answers.map(|option| json!({ "poll_media": { "text": option.label } }));
        json!({
            "question": { "text": poll.question },
            "answers": answers.collect::<Vec<_>>(),
            "duration": hours,
            "allow_multiselect": poll.multiple,
        })
    })
}

fn poll_as_text(poll: &Poll) -> String {
    let mut out = format!("\n**Poll: {}**\n", escaped(&poll.question));
    for option in &poll.options {
        out += &format!("- {}\n", escaped(&option.label));
    }
    out + "-# Votes count in the Space only."
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::PollOption;

    fn poll(ranked: bool, label: &str) -> Poll {
        Poll {
            question: "Which?".to_owned(),
            close_at: Some(now_ms() + 90 * 60 * 1000),
            created_by: None,
            created_at: 0,
            options: vec![PollOption {
                position: 0,
                label: label.to_owned(),
                votes: 0,
            }],
            voted_option: None,
            ranked,
            voted_ranking: None,
            multiple: false,
            voted_options: None,
            runoff: None,
        }
    }

    #[test]
    fn a_poll_goes_as_a_poll_only_where_it_fits() {
        let fitting = poll_for_discord(&poll(false, "one")).unwrap();
        assert_eq!(fitting["duration"], 2);
        assert!(poll_for_discord(&poll(true, "one")).is_none());
        assert!(poll_for_discord(&poll(false, &"x".repeat(56))).is_none());
    }

    #[test]
    fn a_card_without_a_public_picture_goes_without_one() {
        let card = json!({ "title": "t", "image": { "url": "http://10.0.0.1/a" },
            "thumbnail": { "url": "https://ok.example/a" } });
        let sent = sendable(card);
        assert_eq!(
            (sent.get("image"), sent["thumbnail"].is_object()),
            (None, true)
        );
    }

    #[test]
    fn a_name_in_a_quote_is_no_markup() {
        assert_eq!(escaped("*a* <@1>"), "\\*a\\* \\<\\@1>");
    }
}
