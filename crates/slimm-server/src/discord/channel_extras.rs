// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot gave a channel and slim-m has no place for, kept beside it (migration 0328).

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::extras::SentText;
use crate::hidden_chars::is_hidden_char;

/// Longest topic and name the native API stores.
const TOPIC_MAX: usize = 256;
const NAME_MAX: usize = crate::limits::MAX_NAME_CHARS;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct ChannelExtras {
    /// Used only while the native topic is still what this one became.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) topic: Option<SentText>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub(crate) nsfw: bool,
    /// Bots take it for a forum: every post is a message with a thread of its own.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub(crate) forum: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) thread: Option<ThreadExtra>,
}

/// What a thread has there and not here. For one that hangs off a message this is kept under
/// the message; a private one is a channel of its own that says here where it belongs.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct ThreadExtra {
    /// Used only while the native name is still what this one became.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) name: Option<SentText>,
    /// The channel a private thread belongs to.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) under: Option<Uuid>,
    /// The bot that made it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) owner: Option<Uuid>,
    /// When it was put away. A message after that takes it out again.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) archived_at: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) rest_minutes: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) invitable: Option<bool>,
}

impl ChannelExtras {
    pub(crate) fn read(body: Option<&str>) -> Self {
        let read = body.and_then(|body| serde_json::from_str(body).ok());
        read.unwrap_or_default()
    }

    /// The stored form, or `None` when there is nothing to keep.
    pub(crate) fn write(&self) -> Option<String> {
        (self != &Self::default()).then(|| serde_json::to_string(self).unwrap_or_default())
    }

    /// Keeps `sent` if the native API holds it only in part, and answers what it holds.
    pub(crate) fn keep_topic(&mut self, sent: &str) -> String {
        let native = one_line(sent, TOPIC_MAX);
        self.topic = (native != sent).then(|| SentText::new(sent, &native));
        native
    }

    pub(crate) fn topic_of(&self, native: Option<&str>) -> Option<String> {
        let kept = self.topic.as_ref();
        let kept = kept.and_then(|kept| kept.of(native.unwrap_or_default()));
        kept.or(native).map(str::to_owned)
    }
}

/// `text` as the native API takes it: one line, nothing invisible, at most `max` characters.
fn one_line(text: &str, max: usize) -> String {
    let spaced = text
        .chars()
        .map(|c| if c.is_whitespace() { ' ' } else { c });
    let shown: String = spaced.filter(|c| !is_hidden_char(*c)).collect();
    let words: Vec<&str> = shown.split(' ').filter(|word| !word.is_empty()).collect();
    let cut: String = words.join(" ").chars().take(max).collect();
    cut.trim().to_owned()
}

/// A voice channel's or category's name. Empty when nothing of it can be shown.
pub(crate) fn plain_name(name: &str) -> String {
    one_line(name, NAME_MAX)
}

/// A text channel's name, written the way Discord writes them.
pub(crate) fn text_name(name: &str) -> String {
    plain_name(name).to_lowercase().replace(' ', "-")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_topic_comes_back_as_sent_until_it_is_changed_natively() {
        let mut extras = ChannelExtras::default();
        let native = extras.keep_topic("User ID: 5\n\nGuild ID: 6");
        assert_eq!(native, "User ID: 5 Guild ID: 6");
        let read = ChannelExtras::read(extras.write().as_deref());
        let sent = read.topic_of(Some(&native));
        assert_eq!(sent.as_deref(), Some("User ID: 5\n\nGuild ID: 6"));
        assert_eq!(read.topic_of(Some("new")).as_deref(), Some("new"));
        assert_eq!(read.topic_of(None), None);
    }

    #[test]
    fn a_topic_that_fits_needs_nothing_kept() {
        let mut extras = ChannelExtras::default();
        assert_eq!(extras.keep_topic("plain"), "plain");
        assert_eq!(extras.write(), None);
        assert_eq!(extras.keep_topic(&"x".repeat(1024)).len(), TOPIC_MAX);
    }

    #[test]
    fn a_text_channel_is_named_as_discord_names_it() {
        assert_eq!(text_name("Ticket  0001 "), "ticket-0001");
        assert_eq!(text_name("a\u{200B}b"), "ab");
        assert_eq!(text_name("\u{200B}"), "");
        assert_eq!(plain_name("Join  to Create"), "Join to Create");
        assert_eq!(text_name(&"\u{e4}".repeat(100)).chars().count(), NAME_MAX);
    }
}
