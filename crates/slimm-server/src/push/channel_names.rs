// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `<#channel id>` in text that leaves the app as plain words, written as each reader may read
//! it: the channel's name where they see the channel, else `#channel`, as the app draws it.

use std::collections::{HashMap, HashSet};
use std::ops::Range;

use uuid::Uuid;

use super::envelope::{MAX_PREVIEW_NAME_CHARS, truncate};
use super::mention_grammar::{code_span_end, escaped_at};
use crate::code_fences::fenced_ranges;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{Crowd, PushTarget, Store};

/// How many different channels of one message are looked up. A preview has no room for more, and
/// the rest read as `#channel`.
const MAX_CHANNELS: usize = 10;

const UNNAMED: &str = "channel";

/// A text, and what its channel mentions say to whom.
pub(crate) struct ChannelNames {
    text: String,
    tokens: Vec<(Range<usize>, Option<ChannelId>)>,
    seen: HashMap<ChannelId, Seen>,
}

struct Seen {
    name: String,
    by: HashSet<UserId>,
}

impl ChannelNames {
    /// [`ChannelNames::read`] for those of `targets` who get a preview.
    pub(super) async fn for_push(store: &Store, text: String, targets: &[PushTarget]) -> Self {
        let readers: HashSet<UserId> = targets
            .iter()
            .filter(|target| target.include_content)
            .map(|target| target.user_id)
            .collect();
        let readers: Vec<UserId> = readers.into_iter().collect();
        Self::read(store, text, &readers).await
    }

    /// Reads every mentioned channel once for all of `readers`.
    async fn read(store: &Store, text: String, readers: &[UserId]) -> Self {
        let tokens = tokens(&text);
        let mut wanted = Vec::new();
        for id in tokens.iter().filter_map(|(_, id)| *id) {
            if wanted.len() < MAX_CHANNELS && !wanted.contains(&id) {
                wanted.push(id);
            }
        }
        let crowd = Crowd::of(readers);
        let mut seen = HashMap::new();
        for id in wanted {
            match look_up(store, &crowd, readers, id).await {
                Ok(Some(found)) => _ = seen.insert(id, found),
                Ok(None) => {}
                Err(err) => {
                    tracing::warn!(error = %err, "push: failed to read a mentioned channel");
                }
            }
        }
        Self { text, tokens, seen }
    }

    /// `text` for all of `hearers` at once: a channel is named if every one of them sees it.
    pub(crate) async fn for_everybody(store: &Store, text: String, hearers: &[UserId]) -> String {
        let names = Self::read(store, text, hearers).await;
        names.written(|seen| hearers.iter().all(|hearer| seen.by.contains(hearer)))
    }

    fn text_for(&self, reader: UserId) -> String {
        self.written(|seen| seen.by.contains(&reader))
    }

    fn written(&self, may_read: impl Fn(&Seen) -> bool) -> String {
        let mut out = String::with_capacity(self.text.len());
        let mut copied = 0;
        for (at, id) in &self.tokens {
            let seen = id.and_then(|id| self.seen.get(&id));
            let name = seen.filter(|seen| may_read(seen));
            out.push_str(&self.text[copied..at.start]);
            out.push('#');
            out.push_str(name.map_or(UNNAMED, |seen| &seen.name));
            copied = at.end;
        }
        out.push_str(&self.text[copied..]);
        out
    }

    /// `targets` by the text they are to get, which is one text for all unless they see
    /// different channels.
    pub(super) fn sorted(&self, targets: Vec<PushTarget>) -> HashMap<String, Vec<PushTarget>> {
        let mut by_text: HashMap<String, Vec<PushTarget>> = HashMap::new();
        for target in targets {
            let text = self.text_for(target.user_id);
            by_text.entry(text).or_default().push(target);
        }
        by_text
    }
}

/// `None` for a channel that is gone, never was, or has no name of its own, as a DM.
async fn look_up(
    store: &Store,
    crowd: &Crowd<'_>,
    readers: &[UserId],
    id: ChannelId,
) -> anyhow::Result<Option<Seen>> {
    let Some(channel) = store.channel(id).await? else {
        return Ok(None);
    };
    let name = channel.name.trim();
    if name.is_empty() {
        return Ok(None);
    }
    let by = crowd
        .holders(store, id, readers, Permissions::VIEW_CHANNEL)
        .await?;
    Ok(Some(Seen {
        name: truncate(name, MAX_PREVIEW_NAME_CHARS, true),
        by: by.into_iter().collect(),
    }))
}

/// Where `text` mentions a channel, code and escaped brackets left out. The same tokens as
/// `_channelMentionPattern` in `message_inline.dart`; one that is no id at all has `None`.
fn tokens(text: &str) -> Vec<(Range<usize>, Option<ChannelId>)> {
    let bytes = text.as_bytes();
    let mut blocks = fenced_ranges(text).into_iter().peekable();
    let mut found = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if let Some(block) = blocks.next_if(|block| block.start <= i) {
            i = block.end.max(i);
        } else if bytes[i] == b'`' {
            i = code_span_end(bytes, i);
        } else if let Some(end) = token_end(bytes, i) {
            let id = Uuid::parse_str(&text[i + 2..end - 1]).ok().map(ChannelId);
            found.push((i..end, id));
            i = end;
        } else {
            i += 1;
        }
    }
    found
}

fn token_end(bytes: &[u8], at: usize) -> Option<usize> {
    if !bytes[at..].starts_with(b"<#") || escaped_at(bytes, at) {
        return None;
    }
    let start = at + 2;
    let len = bytes[start..]
        .iter()
        .take_while(|b| b.is_ascii_hexdigit() || **b == b'-')
        .count();
    let end = start + len;
    ((32..=36).contains(&len) && bytes.get(end) == Some(&b'>')).then_some(end + 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "018f0000-0000-7000-8000-000000000001";

    fn read(text: &str, name: &str, by: &[UserId]) -> ChannelNames {
        let id = ChannelId(Uuid::parse_str(ID).unwrap());
        let seen = Seen {
            name: name.to_owned(),
            by: by.iter().copied().collect(),
        };
        ChannelNames {
            text: text.to_owned(),
            tokens: tokens(text),
            seen: HashMap::from([(id, seen)]),
        }
    }

    #[test]
    fn code_escapes_and_other_brackets_stay_as_typed() {
        let reader = UserId::generate();
        for text in [
            format!("`<#{ID}>`"),
            format!("```\n<#{ID}>\n```"),
            format!("\\<#{ID}>"),
            format!("<#{ID}"),
            "<#12345>".to_owned(),
        ] {
            assert_eq!(read(&text, "plans", &[reader]).text_for(reader), text);
        }
    }

    #[test]
    fn a_name_is_only_for_those_who_see_the_channel() {
        let (one, other) = (UserId::generate(), UserId::generate());
        let names = read(&format!("\u{e9} <#{ID}>, <#{ID}>!"), "plans", &[one]);
        assert_eq!(names.text_for(one), "\u{e9} #plans, #plans!");
        assert_eq!(names.text_for(other), "\u{e9} #channel, #channel!");
    }
}
