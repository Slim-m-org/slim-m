// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `{{mention:<caller id>}}` in a module's `message.post` content: the host turns it into a
//! real `@username` for the member that id stands for, so the ordinary mention rules apply.
//!
//! A caller id is an HMAC only this deployment can compute, so a module can name only members
//! it was handed as a caller. A well-formed token that names nobody it may mention reads as
//! [`UNRESOLVED`]; a malformed one stays the literal text it wrote.

use std::collections::HashMap;
use std::ops::Range;

use super::AppState;
use super::module_caller::{caller_name, module_caller_id};
use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, UserId};

/// Most tokens one message may turn into mentions; later ones read as [`UNRESOLVED`].
pub(super) const MAX_TOKEN_MENTIONS: usize = 10;
/// What a well-formed token reads as when it names nobody: no name and no mention.
const UNRESOLVED: &str = "a member";

const OPEN: &str = "{{mention:";
const CLOSE: &str = "}}";
/// A caller id is a SHA-256 HMAC as hex.
const ID_LEN: usize = 64;

/// A post's content with its tokens written out, and the members those tokens named.
pub(super) struct Expanded {
    pub text: String,
    /// Where in `text` each member whose caller id a token held was written, in order.
    pub written: Vec<(Range<usize>, UserId)>,
}

impl Expanded {
    /// Exactly the members the tokens named, whatever name they were written as.
    pub(super) fn named(&self) -> Vec<UserId> {
        let mut named: Vec<UserId> = self.written.iter().map(|(_, user)| *user).collect();
        named.arrange();
        named.dedup();
        named
    }
}

/// `content` with each usable token written as `@username`, or as a name that is not a mention.
pub(super) async fn expand(
    state: &AppState,
    module_id: &str,
    channel: ChannelId,
    content: &str,
) -> Expanded {
    let tokens = find_tokens(content);
    if tokens.is_empty() {
        return Expanded {
            text: content.to_owned(),
            written: Vec::new(),
        };
    }
    let shown = match resolve(state, module_id, channel, &tokens).await {
        Ok(shown) => shown,
        Err(err) => {
            tracing::warn!(%err, "module post: could not expand mentions");
            HashMap::new()
        }
    };
    splice(content, &tokens, &shown)
}

struct Token<'a> {
    start: usize,
    end: usize,
    id: &'a str,
}

fn find_tokens(content: &str) -> Vec<Token<'_>> {
    let mut tokens = Vec::new();
    let mut from = 0;
    while let Some(found) = content[from..].find(OPEN) {
        let start = from + found;
        let id_start = start + OPEN.len();
        let id_end = id_start + ID_LEN;
        let closed = content.get(id_end..id_end + CLOSE.len()) == Some(CLOSE);
        match content.get(id_start..id_end) {
            Some(id) if closed && id.bytes().all(|b| b.is_ascii_hexdigit()) => {
                tokens.push(Token {
                    start,
                    end: id_end + CLOSE.len(),
                    id,
                });
                from = id_end + CLOSE.len();
            }
            _ => from = id_start,
        }
    }
    tokens
}

/// How each token's id is to be written, for the ids that belong to a member who can see `channel`.
async fn resolve(
    state: &AppState,
    module_id: &str,
    channel: ChannelId,
    tokens: &[Token<'_>],
) -> anyhow::Result<HashMap<String, (UserId, String)>> {
    let key = state.store.module_caller_key().await?;
    let wanted: Vec<String> = tokens
        .iter()
        .take(MAX_TOKEN_MENTIONS)
        .map(|t| t.id.to_ascii_lowercase())
        .collect();
    let named: Vec<UserId> = state
        .store
        .all_live_user_ids()
        .await?
        .into_iter()
        .filter(|user| wanted.contains(&module_caller_id(&key, module_id, *user)))
        .collect();
    let viewers = state.store.viewers_among(channel, &named).await?;
    let profiles = state.store.user_profiles(&viewers).await?;
    let mut shown = HashMap::new();
    for profile in profiles {
        let id = module_caller_id(&key, module_id, profile.id);
        let text = if mentionable(&profile.username) {
            format!("@{}", profile.username)
        } else {
            let name = caller_name(&state.store, profile.id)
                .await
                .unwrap_or(profile.username);
            inert(&name)
        };
        shown.insert(id, (profile.id, text));
    }
    Ok(shown)
}

/// `name` with every `@` made the full-width `＠`, which the mention grammar does not read.
pub(super) fn inert(name: &str) -> String {
    name.replace('@', "\u{FF20}")
}

/// The mention grammar drops a trailing `.` or `-`, so such a username cannot be written as one.
pub(super) fn mentionable(username: &str) -> bool {
    !username.ends_with(['.', '-'])
}

fn splice(
    content: &str,
    tokens: &[Token<'_>],
    shown: &HashMap<String, (UserId, String)>,
) -> Expanded {
    let mut out = String::with_capacity(content.len());
    let mut written = Vec::new();
    let mut copied = 0;
    for (index, token) in tokens.iter().enumerate() {
        let named = (index < MAX_TOKEN_MENTIONS)
            .then(|| shown.get(&token.id.to_ascii_lowercase()))
            .flatten();
        out.push_str(&content[copied..token.start]);
        let start = out.len();
        out.push_str(named.map_or(UNRESOLVED, |(_, text)| text.as_str()));
        if let Some((user, _)) = named {
            written.push((start..out.len(), *user));
        }
        if runs_on(&content[token.end..]) {
            out.push(' ');
        }
        copied = token.end;
    }
    out.push_str(&content[copied..]);
    Expanded { text: out, written }
}

/// Whether the text after a mention would read as part of the username.
fn runs_on(rest: &str) -> bool {
    let mut chars = rest.chars();
    match chars.next() {
        Some(c) if c.is_ascii_alphanumeric() || c == '_' => true,
        Some('.' | '-') => chars
            .next()
            .is_some_and(|c| c.is_ascii_alphanumeric() || c == '_'),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id(c: char) -> String {
        c.to_string().repeat(ID_LEN)
    }

    #[test]
    fn only_well_formed_tokens_are_found() {
        let good = format!("a {{{{mention:{}}}}} b", id('a'));
        assert_eq!(find_tokens(&good).len(), 1);
        for bad in [
            "{{mention:abc}}".to_owned(),
            format!("{{{{mention:{}", id('a')),
            format!("{{{{mention:{}}}}}", id('g')),
            format!("{{{{mention:{}}}}}", "é".repeat(ID_LEN / 2)),
        ] {
            assert!(find_tokens(&bad).is_empty(), "{bad}");
        }
    }

    #[test]
    fn a_token_is_replaced_and_one_naming_nobody_reads_as_a_member() {
        let text = format!(
            "{{{{mention:{}}}}} and {{{{mention:{}}}}}!",
            id('a'),
            id('b')
        );
        let tokens = find_tokens(&text);
        let shown = HashMap::from([(id('a'), (UserId::generate(), "@ada".to_owned()))]);
        let out = splice(&text, &tokens, &shown);
        assert_eq!(out.text, "@ada and a member!");
        assert_eq!(out.written, [(0..4, shown[&id('a')].0)]);
    }

    #[test]
    fn tokens_past_the_cap_read_as_a_member() {
        let one = format!("{{{{mention:{}}}}}", id('a'));
        let text = vec![one.clone(); MAX_TOKEN_MENTIONS + 2].join(",");
        let shown = HashMap::from([(id('a'), (UserId::generate(), "@ada".to_owned()))]);
        let out = splice(&text, &find_tokens(&text), &shown).text;
        assert_eq!(out.matches("@ada").count(), MAX_TOKEN_MENTIONS);
        assert_eq!(out.matches(UNRESOLVED).count(), 2);
        assert!(!out.contains("mention:"), "{out}");
    }

    #[test]
    fn a_malformed_token_stays_literal_beside_an_unresolved_one() {
        let text = format!("{{{{mention:abc}}}} {{{{mention:{}}}}}x", id('c'));
        let out = splice(&text, &find_tokens(&text), &HashMap::new()).text;
        assert_eq!(out, "{{mention:abc}} a member x");
    }

    #[test]
    fn a_name_is_written_without_anything_the_mention_grammar_reads() {
        let written = inert("@alice @everyone @here @[Mods]");
        assert!(!written.contains('@'), "{written}");
        assert_eq!(inert("Ada"), "Ada");
    }

    #[test]
    fn text_that_would_join_the_name_gets_a_space() {
        let text = format!("{{{{mention:{}}}}}x {{{{mention:{}}}}}.", id('a'), id('a'));
        let shown = HashMap::from([(id('a'), (UserId::generate(), "@ada".to_owned()))]);
        assert_eq!(
            splice(&text, &find_tokens(&text), &shown).text,
            "@ada x @ada."
        );
    }
}
