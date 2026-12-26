// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Asking Discord who somebody is. The token lives for these two requests and is then revoked.

use std::time::Duration;

use anyhow::ensure;
use serde::Deserialize;
use url::Url;

use crate::config::Config;

const TIMEOUT: Duration = Duration::from_secs(10);
const MAX_NAME_CHARS: usize = 64;

pub struct Discord {
    client_id: String,
    client_secret: String,
    address: String,
    back: String,
    http: reqwest::Client,
}

/// What the proof says of a person. Nothing else that Discord answers is read.
#[derive(Deserialize)]
pub struct Person {
    pub id: String,
    pub username: String,
    pub global_name: Option<String>,
}

#[derive(Deserialize)]
struct Token {
    access_token: String,
}

fn short(text: &str) -> String {
    let plain = text.chars().filter(|c| !c.is_control());
    plain.take(MAX_NAME_CHARS).collect()
}

impl Discord {
    pub fn new(config: &Config) -> anyhow::Result<Self> {
        Ok(Self {
            client_id: config.discord_client_id.clone(),
            client_secret: config.discord_client_secret.clone(),
            address: config.discord_url.trim_end_matches('/').to_owned(),
            back: format!("{}/callback", config.address),
            http: reqwest::Client::builder()
                .timeout(TIMEOUT)
                .redirect(reqwest::redirect::Policy::none())
                .build()?,
        })
    }

    /// Where the page's form may lead, for its content policy.
    pub fn address(&self) -> &str {
        &self.address
    }

    pub fn sign_in(&self, state: &str) -> String {
        let base = format!("{}/oauth2/authorize", self.address);
        let values = [
            ("response_type", "code"),
            ("client_id", &self.client_id),
            ("scope", "identify"),
            ("redirect_uri", &self.back),
            ("state", state),
            ("prompt", "none"),
        ];
        Url::parse_with_params(&base, values).map_or(base, Into::into)
    }

    /// Errors carry no address, since that could hold a code.
    pub async fn person(&self, code: &str) -> anyhow::Result<Person> {
        let found = self.ask(code).await;
        found.map_err(|error| match error.downcast::<reqwest::Error>() {
            Ok(error) => error.without_url().into(),
            Err(error) => error,
        })
    }

    async fn ask(&self, code: &str) -> anyhow::Result<Person> {
        let app = [
            ("client_id", self.client_id.as_str()),
            ("client_secret", self.client_secret.as_str()),
        ];
        let trade = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", self.back.as_str()),
        ];
        let api = format!("{}/api", self.address);
        let token_at = format!("{api}/oauth2/token");
        let asked = self.http.post(token_at).form(&[&app[..], &trade].concat());
        let token: Token = asked.send().await?.error_for_status()?.json().await?;
        let person = self.read(&api, &token).await;
        let given_back = [("token", token.access_token.as_str())];
        let revoke = self
            .http
            .post(format!("{api}/oauth2/token/revoke"))
            .form(&[&app[..], &given_back].concat());
        if revoke.send().await.is_err() {
            tracing::warn!("a token could not be revoked and runs out by itself");
        }
        person
    }

    async fn read(&self, api: &str, token: &Token) -> anyhow::Result<Person> {
        let asked = self.http.get(format!("{api}/users/@me"));
        let answer = asked.bearer_auth(&token.access_token).send().await?;
        let person: Person = answer.error_for_status()?.json().await?;
        let is_id =
            (1..=20).contains(&person.id.len()) && person.id.bytes().all(|b| b.is_ascii_digit());
        ensure!(is_id, "the answer has no id");
        Ok(Person {
            username: short(&person.username),
            global_name: person.global_name.as_deref().map(short),
            id: person.id,
        })
    }
}
