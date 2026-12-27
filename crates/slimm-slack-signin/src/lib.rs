// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "Sign in with Slack", which is OpenID Connect (decision 0164). A Space with a Slack app of its
//! own and the sign-in portal go through this same code.
//!
//! Nothing but the `openid` scope is asked for, so no name, address or picture arrives, and the
//! token is dropped unused: the answer that carries it says who they are already.

use std::time::Duration;

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde::Deserialize;
use serde_json::Value;
use url::Url;

pub const SLACK: &str = "https://slack.com";
/// Who signs, wherever a test points the address.
const ISSUER: &str = SLACK;
const TIMEOUT: Duration = Duration::from_secs(10);
/// How far this server's clock and Slack's may be apart.
const SKEW_S: i64 = 120;
/// Longer than any id Slack has.
const LONGEST_ID: usize = 32;

/// A service answered 429 and wants to be left alone for this many seconds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Busy(pub u64);

/// When a service does not say how long.
const BUSY_S: u64 = 60;

impl std::fmt::Display for Busy {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "asked too often, again in {} s", self.0)
    }
}

impl std::error::Error for Busy {}

impl Busy {
    /// The answer itself, unless it is a 429.
    pub fn check(answer: reqwest::Response) -> Result<reqwest::Response, Self> {
        if answer.status() != reqwest::StatusCode::TOO_MANY_REQUESTS {
            return Ok(answer);
        }
        let said = answer.headers().get(reqwest::header::RETRY_AFTER);
        let said = said.and_then(|said| said.to_str().ok()?.trim().parse().ok());
        Err(Self(said.unwrap_or(BUSY_S)))
    }
}

/// Somebody at Slack: their id counts within their workspace only.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub team: String,
    pub user: String,
}

pub struct SlackApp {
    client_id: String,
    client_secret: String,
    redirect_uri: String,
    address: String,
    http: reqwest::Client,
}

impl SlackApp {
    /// Reads from Slack at `address`; tests point it at a made-up one.
    pub fn at(
        address: &str,
        (client_id, client_secret): (&str, &str),
        redirect_uri: &str,
    ) -> anyhow::Result<Self> {
        let http = reqwest::Client::builder()
            .timeout(TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .build()?;
        Url::parse(address)?;
        Ok(Self {
            client_id: client_id.to_owned(),
            client_secret: client_secret.to_owned(),
            redirect_uri: redirect_uri.to_owned(),
            address: address.trim_end_matches('/').to_owned(),
            http,
        })
    }

    pub fn address(&self) -> &str {
        &self.address
    }

    /// Where the browser goes. `nonce` comes back inside the answer to [`SlackApp::person`].
    pub fn sign_in(&self, state: &str, nonce: &str) -> String {
        let base = format!("{}/openid/connect/authorize", self.address);
        let values = [
            ("response_type", "code"),
            ("client_id", &self.client_id),
            ("scope", "openid"),
            ("redirect_uri", &self.redirect_uri),
            ("state", state),
            ("nonce", nonce),
        ];
        Url::parse_with_params(&base, values).map_or(base, Into::into)
    }

    /// Who came back with `code`. Errors carry no address, since that could hold a code.
    pub async fn person(&self, code: &str, nonce: &str, now_s: i64) -> anyhow::Result<Person> {
        let asked = self
            .http
            .post(format!("{}/api/openid.connect.token", self.address));
        let asked = asked.form(&[
            ("client_id", self.client_id.as_str()),
            ("client_secret", self.client_secret.as_str()),
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", self.redirect_uri.as_str()),
        ]);
        let answer = asked.send().await.map_err(reqwest::Error::without_url)?;
        let answer = Busy::check(answer)?.error_for_status();
        let answer = answer.map_err(reqwest::Error::without_url)?;
        let read = answer.json().await.map_err(reqwest::Error::without_url);
        let answer: TokenAnswer = read?;
        if !answer.ok {
            let why: String = answer.error.unwrap_or_default().chars().take(64).collect();
            anyhow::bail!("Slack refused the code: {why:?}");
        }
        let token = answer.id_token.unwrap_or_default();
        identity_in(&token, &self.client_id, nonce, now_s)
            .map_err(|why| anyhow::anyhow!("the identity from Slack does not count: {why}"))
    }
}

#[derive(Deserialize)]
struct TokenAnswer {
    ok: bool,
    error: Option<String>,
    id_token: Option<String>,
}

/// Workspace and person of an id token. It came straight from Slack over TLS in answer to our
/// secret, so OpenID Connect Core 3.1.3.7 lets that stand for its signature; the rest is checked.
fn identity_in(
    token: &str,
    client_id: &str,
    nonce: &str,
    now_s: i64,
) -> Result<Person, &'static str> {
    let payload = token.split('.').nth(1).ok_or("no token")?;
    let payload = URL_SAFE_NO_PAD.decode(payload).map_err(|_| "no token")?;
    let claims: Value = serde_json::from_slice(&payload).map_err(|_| "no token")?;
    let is_ours = match &claims["aud"] {
        Value::Array(all) => all.len() == 1 && all[0] == client_id,
        one => one == client_id,
    };
    if claims["iss"] != ISSUER {
        return Err("another issuer");
    }
    if !is_ours {
        return Err("meant for another app");
    }
    if claims["nonce"] != nonce {
        return Err("from another sign-in");
    }
    if claims["exp"]
        .as_i64()
        .is_none_or(|exp| exp + SKEW_S < now_s)
    {
        return Err("too old");
    }
    if claims["iat"]
        .as_i64()
        .is_none_or(|iat| iat > now_s + SKEW_S)
    {
        return Err("from the future");
    }
    let id = |name: &str| {
        let id = claims[name].as_str().filter(|id| is_id(id));
        id.map(str::to_owned).ok_or("it does not say who, or where")
    };
    let (team, user) = (
        id("https://slack.com/team_id")?,
        id("https://slack.com/user_id")?,
    );
    // Somebody in an Enterprise organization can have two ids, and only one is in an export.
    if claims["sub"] != user {
        return Err("it names two people");
    }
    Ok(Person { team, user })
}

/// Whether this has the shape of an id at Slack.
pub fn is_id(id: &str) -> bool {
    (1..=LONGEST_ID).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric())
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn token(change: impl FnOnce(&mut Value)) -> String {
        let mut claims = json!({ "iss": ISSUER, "sub": "U1", "aud": "client", "nonce": "n",
            "iat": 1000, "exp": 1300, "https://slack.com/team_id": "T1", "https://slack.com/user_id": "U1" });
        change(&mut claims);
        format!("e30.{}.c2ln", URL_SAFE_NO_PAD.encode(claims.to_string()))
    }

    fn read(token: &str) -> Result<Person, &'static str> {
        identity_in(token, "client", "n", 1100)
    }

    #[test]
    fn a_whole_token_says_who_and_where() {
        let both = Ok(Person {
            team: "T1".to_owned(),
            user: "U1".to_owned(),
        });
        assert_eq!(read(&token(|_| ())), both);
        assert_eq!(read(&token(|c| c["aud"] = json!(["client"]))), both);
    }

    #[test]
    fn a_token_that_is_not_for_this_visit_says_nothing() {
        let wrong: [(&str, Value); 13] = [
            ("iss", json!("https://slack.example")),
            ("aud", json!("another")),
            ("aud", json!(["client", "another"])),
            ("nonce", json!("m")),
            ("nonce", Value::Null),
            ("exp", json!(900)),
            ("exp", Value::Null),
            ("iat", json!(9000)),
            ("sub", json!("W1")),
            ("https://slack.com/team_id", Value::Null),
            ("https://slack.com/team_id", json!("T1:2")),
            ("https://slack.com/user_id", json!("")),
            ("https://slack.com/user_id", json!("U".repeat(33))),
        ];
        for (claim, value) in wrong {
            let said = read(&token(|c| c[claim] = value.clone()));
            assert!(said.is_err(), "{claim}: {value}");
        }
        for broken in ["", "a.b.c", "e30.e30.", "x"] {
            assert!(read(broken).is_err(), "{broken}");
        }
    }
}
