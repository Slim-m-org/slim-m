// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A page's `store` frames (decision 0149): a small key-value store of opaque JSON, private to each
//! member or shared for everyone who can open the app to read. What the values mean is the module's business.

use serde::Deserialize;
use serde_json::{Value, json};

use super::tickets::Grant;
use crate::arrange::Arrange as _;
use crate::http::module_caller::{module_caller_id, shown_names};
use crate::store::{
    MAX_WEB_APP_BYTES, MAX_WEB_APP_KEYS, MAX_WEB_APP_VALUE_BYTES, SharedEntry, SharedRange, Store,
    WebAppSlot, WebAppWrite,
};

/// Longest key, in characters.
const MAX_KEY: usize = 64;
/// Entries in one `list` answer.
const PAGE_ENTRIES: usize = 50;
/// Sorts after every character a key may hold, so a prefix plus this ends its range.
const PAST_PREFIX: char = '\u{7f}';
/// Sorts before every character a key may hold, so a key plus this ends a range of just that key.
const PAST_KEY: char = ' ';

/// One request; `id` comes back with its answer.
#[derive(Deserialize)]
pub(super) struct Request {
    id: u64,
    #[serde(default)]
    shared: bool,
    #[serde(flatten)]
    op: Op,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
enum Op {
    Get {
        key: String,
    },
    Set {
        key: String,
        d: Value,
        #[serde(default)]
        ver: Option<i64>,
    },
    Delete {
        key: String,
        #[serde(default)]
        ver: Option<i64>,
    },
    Keys,
    List {
        #[serde(default)]
        key: Option<String>,
        #[serde(default)]
        prefix: Option<String>,
        #[serde(default)]
        after: Option<String>,
    },
}

/// What `welcome` says about the store, so a page never has to guess whether it is there.
pub(super) fn offer(shared: bool) -> Value {
    json!({
        "shared": shared, "max_value_bytes": MAX_WEB_APP_VALUE_BYTES,
        "max_keys": MAX_WEB_APP_KEYS, "max_bytes": MAX_WEB_APP_BYTES,
    })
}

/// The answer to a `store` frame that is JSON with an `id` but not a request this server knows.
pub(super) fn unreadable(text: &str) -> Option<String> {
    let frame: Value = serde_json::from_str(text).ok()?;
    let id = frame["id"].as_u64().filter(|_| frame["t"] == "store")?;
    Some(reply(id, Err(Refusal::why("bad_request"))))
}

/// The answer to a request over the member's budget.
pub(super) fn busy(request: &Request) -> String {
    reply(request.id, Err(Refusal::why("busy")))
}

/// Runs `request` for the member `grant` names; `may_share` is whether the admin approved the shared half.
pub(super) async fn answer(
    store: &Store,
    (grant, may_share): (&Grant, bool),
    request: Request,
) -> String {
    let id = request.id;
    let outcome = if request.shared && !may_share {
        Err(Refusal::why("not_shared"))
    } else {
        run(store, grant, request).await
    };
    reply(id, outcome)
}

/// Why a request did nothing, and what else its answer carries.
struct Refusal {
    error: &'static str,
    with: Value,
}

impl Refusal {
    fn why(error: &'static str) -> Self {
        Self {
            error,
            with: json!({}),
        }
    }
}

impl From<anyhow::Error> for Refusal {
    fn from(err: anyhow::Error) -> Self {
        tracing::warn!(error = %err, "a web app's store request failed");
        Self::why("failed")
    }
}

fn reply(id: u64, outcome: Result<Value, Refusal>) -> String {
    let (mut body, error) = match outcome {
        Ok(body) => (body, None),
        Err(refusal) => (refusal.with, Some(refusal.error)),
    };
    body["t"] = json!("store");
    body["id"] = json!(id);
    body["ok"] = json!(error.is_none());
    if let Some(error) = error {
        body["error"] = json!(error);
    }
    body.to_string()
}

async fn run(store: &Store, grant: &Grant, request: Request) -> Result<Value, Refusal> {
    let shared = request.shared;
    match request.op {
        Op::Get { key } => {
            let found = store.web_app_value(slot(grant, shared, &key)?).await?;
            Ok(match found {
                Some(v) => json!({"d": parsed(&v.value), "ver": v.version}),
                None => json!({"d": null, "ver": 0}),
            })
        }
        Op::Set { key, d, ver } => {
            let text = d.to_string();
            if text.len() > MAX_WEB_APP_VALUE_BYTES {
                return Err(Refusal::why("too_big"));
            }
            write(store, slot(grant, shared, &key)?, Some(&text), ver).await
        }
        Op::Delete { key, ver } => write(store, slot(grant, shared, &key)?, None, ver).await,
        Op::Keys => {
            let keys = store
                .web_app_keys(&grant.module_id, grant.user, shared)
                .await?;
            Ok(json!({"keys": keys}))
        }
        Op::List { .. } if !shared => Err(Refusal::why("bad_request")),
        Op::List { key, prefix, after } => {
            let (from, until) = range(key, prefix)?;
            let after = after.map(|a| cursor(&a)).transpose()?;
            let mut found = store
                .shared_web_app_entries(
                    &grant.module_id,
                    SharedRange {
                        from: &from,
                        until: &until,
                        after: after.as_ref().map(|(k, id)| (k.as_str(), *id)),
                        limit: i64::try_from(PAGE_ENTRIES + 1).unwrap_or(i64::MAX),
                    },
                )
                .await?;
            let more = found.len() > PAGE_ENTRIES;
            found.truncate(PAGE_ENTRIES);
            let next = found
                .last()
                .filter(|_| more)
                .map(|e| format!("{}:{}", e.id, e.key));
            let entries = shown(store, grant, &found).await?;
            Ok(json!({"entries": entries, "next": next}))
        }
    }
}

async fn write(
    store: &Store,
    slot: WebAppSlot<'_>,
    value: Option<&str>,
    expect: Option<i64>,
) -> Result<Value, Refusal> {
    match store.write_web_app_value(slot, value, expect).await? {
        WebAppWrite::Done(version) => Ok(json!({"ver": version})),
        WebAppWrite::Changed(now) => Err(Refusal {
            error: "changed",
            with: match now {
                Some(v) => json!({"d": parsed(&v.value), "ver": v.version}),
                None => json!({"d": null, "ver": 0}),
            },
        }),
        WebAppWrite::Full => Err(Refusal::why("full")),
        WebAppWrite::Gone => Err(Refusal::why("failed")),
    }
}

/// Shared entries as a page sees them: a name and an id that means nothing outside this module.
async fn shown(store: &Store, grant: &Grant, found: &[SharedEntry]) -> anyhow::Result<Vec<Value>> {
    let mut users: Vec<_> = found.iter().map(|e| e.user).collect();
    users.arrange_by_key(|u| u.0);
    users.dedup();
    let names = shown_names(store, &users).await?;
    let key = store.module_caller_key().await?;
    Ok(found
        .iter()
        .map(|e| {
            json!({
                "key": e.key, "d": parsed(&e.value), "ver": e.version,
                "name": names.get(&e.user).map_or("Player", String::as_str),
                "by": module_caller_id(&key, &grant.module_id, e.user),
                "mine": e.user == grant.user,
            })
        })
        .collect())
}

fn parsed(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or(Value::Null)
}

fn slot<'a>(grant: &'a Grant, shared: bool, key: &'a str) -> Result<WebAppSlot<'a>, Refusal> {
    if key.is_empty() || !is_key_text(key) {
        return Err(Refusal::why("bad_key"));
    }
    Ok(WebAppSlot {
        module_id: &grant.module_id,
        user: grant.user,
        shared,
        key,
    })
}

fn is_key_text(text: &str) -> bool {
    text.len() <= MAX_KEY
        && text
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._:/-".contains(&b))
}

/// The keys a `list` covers: one key, every key with a prefix, or with neither, all of them.
fn range(key: Option<String>, prefix: Option<String>) -> Result<(String, String), Refusal> {
    let (text, end) = match (key, prefix) {
        (Some(_), Some(_)) => return Err(Refusal::why("bad_request")),
        (Some(key), None) if key.is_empty() => return Err(Refusal::why("bad_key")),
        (Some(key), None) => (key, PAST_KEY),
        (None, prefix) => (prefix.unwrap_or_default(), PAST_PREFIX),
    };
    if !is_key_text(&text) {
        return Err(Refusal::why("bad_key"));
    }
    let until = format!("{text}{end}");
    Ok((text, until))
}

/// The entry a `next` named: its id, a colon and its key.
fn cursor(text: &str) -> Result<(String, i64), Refusal> {
    text.split_once(':')
        .filter(|(_, key)| is_key_text(key))
        .and_then(|(id, key)| Some((key.to_owned(), id.parse().ok()?)))
        .ok_or_else(|| Refusal::why("bad_request"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_range_for_one_key_ends_before_every_longer_key() {
        let (from, until) = range(Some("score".into()), None).ok().unwrap();
        for other in [
            "score-", "score.a", "score/a", "score0", "score:a", "scoreA",
        ] {
            assert!(other >= until.as_str(), "{other}");
        }
        assert!("score" >= from.as_str() && "score" < until.as_str());
    }

    #[test]
    fn a_prefix_covers_every_key_that_starts_with_it_and_no_other() {
        let (from, until) = range(None, Some("level:".into())).ok().unwrap();
        for inside in ["level:", "level:1", "level:zz"] {
            assert!(
                inside >= from.as_str() && inside < until.as_str(),
                "{inside}"
            );
        }
        assert!("level" < from.as_str() && "levels" >= until.as_str());
    }

    #[test]
    fn keys_are_short_and_plain() {
        assert!(is_key_text("a.b_c-d/e:9"));
        assert!(!is_key_text("a b"));
        assert!(!is_key_text("caf\u{e9}"));
        assert!(!is_key_text(&"k".repeat(65)));
    }
}
