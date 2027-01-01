// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The line between this server and whoever hosts it (docs/discord-compat/hosted-move.md).
//!
//! Each direction has a word of its own, made from the data key, which both sides have.

mod answer;

use std::sync::Arc;
use std::time::Duration;

use anyhow::ensure;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as BASE64;
use serde::Serialize;
use sha2::{Digest, Sha256};

pub use answer::{Notes, Page, Person, State, Sync, SyncAsk};

use crate::config::Config;
use crate::data_key::DataKey;
use crate::ids::UserId;
use crate::net_guard::read_capped;

const FROM_SPACE: &[u8] = b"slimm host line v1: from space";
const FROM_HOST: &[u8] = b"slimm host line v1: from host";
const TIMEOUT: Duration = Duration::from_secs(10);
const LONGEST_ANSWER: usize = 256 * 1024;

/// What this server and its host show each other.
struct Words {
    from_space: String,
    from_host: String,
}

impl Words {
    fn of(key: &DataKey) -> Self {
        let word = |info| BASE64.encode(key.subkey(info));
        Self {
            from_space: word(FROM_SPACE),
            from_host: word(FROM_HOST),
        }
    }
}

/// The configured line, or nothing on a server that nobody hosts. An `Extension` of the router,
/// like the services members can link.
#[derive(Clone)]
pub struct HostLine {
    inner: Arc<Line>,
}

struct Line {
    url: String,
    reset_url: Option<String>,
    words: Words,
    http: reqwest::Client,
}

/// Why the host did not do it.
#[derive(Debug, PartialEq, Eq)]
pub enum Refused {
    /// One of the words it has for that.
    Because(&'static str),
    /// Asked too often.
    Wait { seconds: u64 },
    /// No answer, or none that can be read.
    Away,
}

/// The words of a refusal that apps know.
const REASONS: [&str; 8] = [
    "discord_away",
    "too_often",
    "needs_owner",
    "not_yours",
    "taken",
    "other_copy",
    "not_now",
    "closed",
];
const NOT_NOW: &str = "not_now";
const TOO_OFTEN: &str = "too_often";

#[derive(Serialize)]
struct Asked<T: Serialize> {
    owner: String,
    #[serde(flatten)]
    more: T,
}

impl HostLine {
    /// `None` without `SLIMM_HOST_LINE_URL`.
    pub fn new(config: &Config, key: &DataKey) -> anyhow::Result<Option<Self>> {
        let Some(url) = config.host_line_url.as_deref() else {
            return Ok(None);
        };
        let reset_url = config.host_reset_url.as_deref();
        for address in [Some(url), reset_url].into_iter().flatten() {
            ensure!(is_web(address), "the address of the host is not http");
        }
        let http = reqwest::Client::builder()
            .timeout(TIMEOUT)
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        Ok(Some(Self {
            inner: Arc::new(Line {
                url: url.trim_end_matches('/').to_owned(),
                reset_url: reset_url.map(str::to_owned),
                words: Words::of(key),
                http,
            }),
        }))
    }

    /// Where the owner shows the host who they are after losing their password.
    pub fn reset_url(&self) -> Option<&str> {
        self.inner.reset_url.as_deref()
    }

    /// The key under which the host vouches for a member.
    pub(crate) fn vouching_key(&self) -> &str {
        &self.inner.words.from_host
    }

    /// Whether `shown` is the word of the host.
    pub(crate) fn is_the_host(&self, shown: Option<&str>) -> bool {
        // Digests, so that the time it takes says nothing about how much of a guess was right.
        let known = Sha256::digest(&self.inner.words.from_host);
        shown.is_some_and(|it| Sha256::digest(it) == known)
    }

    /// Asks the host for `what` in the name of this Space's owner.
    pub async fn ask<A: serde::de::DeserializeOwned>(
        &self,
        what: &str,
        owner: UserId,
        more: impl Serialize,
    ) -> Result<A, Refused> {
        let line = &self.inner;
        let asked = Asked {
            owner: owner.to_string(),
            more,
        };
        let answer = line
            .http
            .post(format!("{}/{what}", line.url))
            .bearer_auth(&line.words.from_space)
            .json(&asked)
            .send()
            .await
            .map_err(|error| away(what, &error.without_url()))?;
        let status = answer.status();
        let wait = answer.headers().get("retry-after").cloned();
        let body = read_capped(answer, LONGEST_ANSWER).await;
        let body = body.map_err(|error| away(what, &format!("{error:?}")))?;
        if status.is_success() {
            // Without the reason: it can hold a part of the answer.
            return serde_json::from_slice(&body).map_err(|_| away(what, &"unreadable"));
        }
        match status.as_u16() {
            409 => Err(Refused::Because(reason_in(&body))),
            429 => {
                let seconds = wait.and_then(|it| it.to_str().ok()?.parse().ok());
                Err(Refused::Wait {
                    seconds: seconds.unwrap_or(5),
                })
            }
            _ => Err(away(what, &status)),
        }
    }
}

fn away(what: &str, why: &dyn std::fmt::Display) -> Refused {
    tracing::warn!(what, %why, "the host of this server does not answer");
    Refused::Away
}

/// A word this version does not know means no more than "not now".
fn reason_in(body: &[u8]) -> &'static str {
    #[derive(serde::Deserialize)]
    struct Refusal {
        code: String,
    }
    let said = serde_json::from_slice::<Refusal>(body).ok();
    let known = said.and_then(|it| REASONS.into_iter().find(|word| *word == it.code));
    known.unwrap_or(NOT_NOW)
}

impl Refused {
    pub fn code(&self) -> &'static str {
        match self {
            Self::Because(code) => code,
            Self::Wait { .. } => TOO_OFTEN,
            Self::Away => "host_away",
        }
    }
}

/// Whether an app may open it in a browser.
fn is_web(address: &str) -> bool {
    url::Url::parse(address).is_ok_and(|it| matches!(it.scheme(), "http" | "https"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data_key::parse_key;

    /// Both sides test against this pair; the host's own test has the same one.
    #[test]
    fn both_words_come_from_the_data_key_as_the_host_makes_them() {
        let examples: serde_json::Value =
            serde_json::from_str(include_str!("../tests/fixtures/host_line.json")).unwrap();
        let text = |name: &str| examples["key"][name].as_str().unwrap().to_owned();
        let words = Words::of(&parse_key(&text("data_key")).unwrap());
        assert_eq!(words.from_space, text("from_space"));
        assert_eq!(words.from_host, text("from_host"));
    }

    #[test]
    fn an_unknown_reason_reads_as_not_now() {
        assert_eq!(reason_in(br#"{"code":"taken"}"#), "taken");
        for body in [&b"{\"code\":\"new_word\"}"[..], b"", b"<html>"] {
            assert_eq!(reason_in(body), NOT_NOW);
        }
    }
}
