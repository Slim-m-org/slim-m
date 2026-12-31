// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the gate of whoever hosts a Space answers itself, beside everything it passes on.

use reqwest::Method;
use serde_json::{Value, json};

use crate::error::ReadError;
use crate::http::{Call, Http};
use crate::reader::{Config, FIRST, Token, id_of};

pub struct Gate {
    http: Http,
}

impl Gate {
    pub fn new(key: &str, config: &Config) -> Result<Self, ReadError> {
        let http = Http::new(Token::new(key), config)?;
        Ok(Self { http })
    }

    /// How the sync stands, in the host's words. Asked once: it is asked again soon anyway.
    pub async fn sync(&self) -> Result<Value, ReadError> {
        let call = Call::new(Method::GET, "/hosted/sync").once();
        self.http.call(FIRST, call).await
    }

    /// The number and name of the host's bot.
    pub async fn bot(&self) -> Result<(u64, String), ReadError> {
        let me = self.http.get(FIRST, "/users/@me").await?;
        let id = id_of(&me["id"]);
        let id = id.ok_or_else(|| ReadError::Unavailable("the bot has no id".to_owned()))?;
        Ok((id, me["username"].as_str().unwrap_or("bot").to_owned()))
    }

    /// Everybody whose pings are worth waking this Space for, by their number at Discord.
    pub async fn tell_people(&self, people: &[u64]) -> Result<(), ReadError> {
        let people: Vec<String> = people.iter().map(u64::to_string).collect();
        let body = json!({ "people": people });
        let call = Call::new(Method::PUT, "/hosted/sync/people").json(&body);
        self.http.call(FIRST, call).await.map(drop)
    }
}
