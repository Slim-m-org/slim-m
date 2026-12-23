// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot sent and slim-m has no place for, kept beside the message (migration 0321).
//!
//! Only the difference is kept. Text the native API could have changed since, by
//! an edit or a moderation module, is used only while it still belongs to the
//! stored message.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use slimm_discord::component::Component;
use slimm_discord::embed::Embed;
use slimm_discord::emoji::PartialEmoji;
use slimm_discord::poll::PollMedia;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct Extras {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) text: Option<SentText>,
    /// By embed, in order.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) embeds: Vec<EmbedExtra>,
    /// Which picture of ours an address in the embeds or the layout meant, by that address.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub(crate) pictures: BTreeMap<String, String>,
    /// By `custom_id`, or the address of a link button.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub(crate) controls: BTreeMap<String, ControlExtra>,
    /// The sent layout, for messages built from the newer components.
    #[serde(
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "slimm_discord::loose::nested"
    )]
    pub(crate) layout: Vec<Component>,
    /// An upload's alternative text, by the file's hash.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub(crate) descriptions: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "is_zero")]
    pub(crate) flags: i64,
    /// Which command or press this message answers.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) interaction: Option<InteractionExtra>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) nonce: Option<Value>,
    /// The webhook the bot posted this through.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) webhook: Option<WebhookExtra>,
    /// The answers of the poll, in order.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) poll: Vec<PollExtra>,
}

/// One answer of a poll.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub(crate) struct PollExtra {
    /// What it became here; a moderation module may have changed it since.
    pub(crate) shown: String,
    pub(crate) media: PollMedia,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct WebhookExtra {
    pub(crate) id: uuid::Uuid,
    /// As sent, and what of it people were to be shown. A moderation module may have changed that,
    /// and then its name is the one everybody gets.
    pub(crate) name: String,
    pub(crate) shown: String,
}

impl WebhookExtra {
    /// The name as sent, if `stored` is still what became of it.
    pub(crate) fn name_for<'a>(&'a self, stored: Option<&'a str>) -> &'a str {
        match stored {
            Some(stored) if stored != self.shown => stored,
            _ => &self.name,
        }
    }
}

/// The text as sent, and the hash of the native text it became.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub(crate) struct SentText {
    pub(crate) sent: String,
    stored: String,
}

/// An embed as sent, and the hash of the texts it was stored with.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct EmbedExtra {
    #[serde(deserialize_with = "slimm_discord::loose::nested")]
    pub(crate) sent: Embed,
    stored: String,
}

impl SentText {
    pub(crate) fn new(sent: &str, native: &str) -> Self {
        Self {
            sent: sent.to_owned(),
            stored: fingerprint(native),
        }
    }

    /// The text as sent, if `native` is still what it became.
    pub(crate) fn of(&self, native: &str) -> Option<&str> {
        (self.stored == fingerprint(native)).then_some(self.sent.as_str())
    }
}

impl EmbedExtra {
    pub(crate) fn new(sent: Embed, native: &Embed) -> Self {
        Self {
            sent,
            stored: embed_fingerprint(native),
        }
    }

    /// Whether `native`, as read back, is still what was stored for it.
    pub(crate) fn is_for(&self, native: &Embed) -> bool {
        self.stored == embed_fingerprint(native)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct ControlExtra {
    /// Discord's own style, where slim-m has no such colour.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) style: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) emoji: Option<PartialEmoji>,
    /// The label as sent, where another is shown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) label: Option<String>,
    /// Set when the button was sent without a label.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub(crate) no_label: bool,
    /// A link button's address as sent, where the app has another one or none.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) url: Option<String>,
    /// Whether a button without a usable address was sent disabled; the app shows it so either way.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) disabled: Option<bool>,
    /// A menu other than a text menu, which slim-m shows as one.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) kind: Option<u8>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub(crate) option_emoji: BTreeMap<String, PartialEmoji>,
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub(crate) option_labels: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) channel_types: Option<Value>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct InteractionExtra {
    pub(crate) id: uuid::Uuid,
    pub(crate) kind: u8,
    pub(crate) user: uuid::Uuid,
    /// The full command name, or empty for a press.
    pub(crate) name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) message: Option<uuid::Uuid>,
    /// For a filled-in form: what opened it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) origin: Option<Box<InteractionExtra>>,
}

/// Which parts an edit names; the others stay.
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct Named {
    pub(crate) content: bool,
    pub(crate) embeds: bool,
    pub(crate) components: bool,
    pub(crate) flags: bool,
}

#[expect(
    clippy::trivially_copy_pass_by_ref,
    reason = "serde passes a reference"
)]
fn is_zero(flags: &i64) -> bool {
    *flags == 0
}

/// Trimmed, since the native API trims what it stores.
fn fingerprint(text: &str) -> String {
    crate::media::to_hex(&Sha256::digest(text.trim().as_bytes()))
}

fn embed_fingerprint(embed: &Embed) -> String {
    let author = embed.author.as_ref().map(|author| &author.name);
    let footer = embed.footer.as_ref().map(|footer| &footer.text);
    let fields = embed
        .fields
        .iter()
        .flat_map(|field| [field.name.as_ref(), field.value.as_ref()])
        .flatten();
    let heads = [
        embed.title.as_ref(),
        embed.description.as_ref(),
        author,
        footer,
    ];
    let texts = heads.into_iter().flatten().chain(fields);
    fingerprint(&texts.map(|text| text.trim()).collect::<Vec<_>>().join("\0"))
}

impl Extras {
    pub(crate) fn read(body: &str) -> Self {
        serde_json::from_str(body).unwrap_or_default()
    }

    /// The stored form, or `None` when there is nothing to keep.
    pub(crate) fn write(&self) -> Option<String> {
        (self != &Self::default()).then(|| serde_json::to_string(self).unwrap_or_default())
    }

    /// Keeps the text as sent, for as long as `native` is what is stored for it.
    pub(crate) fn keep_text(&mut self, sent: &str, native: &str) {
        self.text = Some(SentText::new(sent, native));
    }

    /// Takes the parts an edit named from `edit` and leaves the rest as they were.
    pub(crate) fn replace(&mut self, edit: Extras, named: Named) {
        if named.content {
            self.text = edit.text;
        }
        if named.embeds {
            (self.embeds, self.pictures) = (edit.embeds, edit.pictures);
        }
        if named.components {
            (self.controls, self.layout) = (edit.controls, edit.layout);
        }
        if named.flags {
            self.flags = edit.flags;
        }
    }

    /// The text as sent, if `native` is still what it became.
    pub(crate) fn text_of(&self, native: &str) -> Option<&str> {
        self.text.as_ref()?.of(native)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_kept_is_nothing_stored() {
        assert_eq!(Extras::default().write(), None);
    }

    #[test]
    fn an_edit_changes_only_what_it_names() {
        let mut stored = Extras::default();
        stored.keep_text("a", "b");
        stored.flags = 4;
        let named = Named {
            flags: true,
            ..Named::default()
        };
        stored.replace(Extras::default(), named);
        assert_eq!((stored.flags, stored.text_of("b")), (0, Some("a")));
    }

    #[test]
    fn text_changed_since_is_not_given_back() {
        let mut extras = Extras::default();
        extras.keep_text("</play:5>", "/play");
        let read = Extras::read(&extras.write().unwrap());
        assert_eq!(read.text_of("/play"), Some("</play:5>"));
        assert_eq!(read.text_of("censored"), None);
    }
}
