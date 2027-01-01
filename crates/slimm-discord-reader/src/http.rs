// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Requests to Discord: limits, waits and second tries in one place.

use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use reqwest::multipart::{Form, Part};
use reqwest::{Method, StatusCode, header};
use serde_json::Value;

use crate::error::ReadError;
use crate::fair::Lane;
use crate::limits::{Route, number};
use crate::reader::{Config, Token};
use crate::shared::Shared;

pub const AGENT: &str = concat!(
    "DiscordBot (https://github.com/Slim-m-org/slim-m, ",
    env!("CARGO_PKG_VERSION"),
    ")"
);
/// Tries for an answer that never came or came broken; a limit's wait is not one.
const TRIES: u32 = 8;
const MAX_WAIT: Duration = Duration::from_secs(60);
/// A page of a hundred of the longest messages stays far under this.
const MAX_ANSWER: usize = 64 << 20;

pub struct Http {
    client: reqwest::Client,
    api: String,
    token: Token,
    is_gate: bool,
    shared: Arc<Shared>,
}

/// A file on its way to Discord.
#[derive(Debug, Clone)]
pub struct Upload {
    pub name: String,
    pub bytes: Bytes,
}

/// One request. A change that is not safe to repeat has one try: when its answer
/// is lost it ends in [`ReadError::Unavailable`], and may have been done.
pub struct Call<'a> {
    pub method: Method,
    pub path: &'a str,
    pub body: Option<&'a Value>,
    pub files: &'a [Upload],
    pub tries: u32,
    /// The path itself is the key, as with a webhook.
    pub is_open: bool,
}

impl<'a> Call<'a> {
    pub fn new(method: Method, path: &'a str) -> Self {
        Self {
            method,
            path,
            body: None,
            files: &[],
            tries: TRIES,
            is_open: false,
        }
    }

    pub fn json(mut self, body: &'a Value) -> Self {
        self.body = Some(body);
        self
    }

    pub fn files(mut self, files: &'a [Upload]) -> Self {
        self.files = files;
        self
    }

    pub fn once(mut self) -> Self {
        self.tries = 1;
        self
    }

    pub fn open(mut self) -> Self {
        self.is_open = true;
        self
    }

    fn form(&self) -> Form {
        let json = self.body.map_or_else(|| "{}".to_owned(), Value::to_string);
        let files = self.files.iter().enumerate();
        files.fold(
            Form::new().text("payload_json", json),
            |form, (at, file)| {
                let part = Part::stream(file.bytes.clone()).file_name(file.name.clone());
                form.part(format!("files[{at}]"), part)
            },
        )
    }
}

/// What one try gave.
enum Outcome {
    Done(Value),
    Wait(Duration),
    Again(String),
}

pub fn client() -> reqwest::Result<reqwest::Client> {
    client_called(AGENT)
}

pub fn client_called(agent: &str) -> reqwest::Result<reqwest::Client> {
    reqwest::Client::builder()
        .user_agent(agent)
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(10))
        .read_timeout(Duration::from_secs(30))
        .build()
}

impl Http {
    pub fn new(token: Token, config: &Config) -> Result<Self, ReadError> {
        let client = client().map_err(|e| ReadError::Unavailable(e.to_string()))?;
        Ok(Self {
            client,
            api: config.api.trim_end_matches('/').to_owned(),
            is_gate: config.is_gate,
            shared: Shared::of(&config.api, &token, config.per_second),
            token,
        })
    }

    pub fn shared(&self) -> &Arc<Shared> {
        &self.shared
    }

    pub fn token(&self) -> &Token {
        &self.token
    }

    /// `path` may carry a query; only the part before it names the limit.
    pub async fn get(&self, lane: Lane, path: &str) -> Result<Value, ReadError> {
        self.call(lane, Call::new(Method::GET, path)).await
    }

    pub async fn call(&self, lane: Lane, call: Call<'_>) -> Result<Value, ReadError> {
        let place = call.path.split('?').next().unwrap_or(call.path);
        let route = Route::of(&call.method, place);
        let mut failures = 0;
        loop {
            let mut bucket = self.shared.buckets.enter(&route).await;
            bucket.room().await;
            self.shared.fair.turn(lane).await;
            let why = match self.once(&call, &route, &mut bucket).await? {
                Outcome::Done(value) => return Ok(value),
                Outcome::Wait(wait) => {
                    bucket.hold(wait);
                    continue;
                }
                Outcome::Again(why) => why,
            };
            drop(bucket);
            failures += 1;
            if failures >= call.tries {
                return Err(ReadError::Unavailable(why));
            }
            let wait = Duration::from_millis(200) * 2u32.pow(failures.min(8));
            tokio::time::sleep(wait.min(MAX_WAIT)).await;
        }
    }

    async fn once(
        &self,
        call: &Call<'_>,
        route: &Route,
        bucket: &mut crate::limits::Bucket,
    ) -> Result<Outcome, ReadError> {
        let address = format!("{}{}", self.api, call.path);
        let mut request = self.client.request(call.method.clone(), address);
        if self.is_gate || !call.is_open {
            request = request.header(header::AUTHORIZATION, self.token.header());
        }
        if !call.files.is_empty() {
            request = request.multipart(call.form());
        } else if let Some(body) = call.body {
            request = request.json(body);
        }
        // `without_url` keeps ids out of logs that an error may reach.
        let answer = match request.send().await {
            Ok(answer) => answer,
            Err(err) => return Ok(Outcome::Again(err.without_url().to_string())),
        };
        let status = answer.status();
        let headers = answer.headers().clone();
        self.shared.buckets.learn_name(route, &headers);
        bucket.learn(&headers);
        let bytes = match body_of(answer, MAX_ANSWER).await {
            Ok(Some(bytes)) => bytes,
            Ok(None) => {
                return Err(ReadError::Refused {
                    status: status.as_u16(),
                    code: 0,
                });
            }
            Err(err) => return Ok(Outcome::Again(err.without_url().to_string())),
        };
        let value = serde_json::from_slice::<Value>(&bytes);
        match status {
            StatusCode::TOO_MANY_REQUESTS => {
                let said = value.ok().and_then(|v| {
                    let global = v["global"].as_bool().unwrap_or(false);
                    Some((v["retry_after"].as_f64()?, global))
                });
                let (seconds, global) = said
                    .or_else(|| Some((number(&headers, "retry-after")?, false)))
                    .unwrap_or((5.0, false));
                let wait = hold_for(seconds);
                if global {
                    self.shared.fair.hold(wait);
                }
                Ok(Outcome::Wait(wait))
            }
            _ if status.is_server_error() => Ok(Outcome::Again(format!("status {status}"))),
            _ if status == StatusCode::NO_CONTENT => Ok(Outcome::Done(Value::Null)),
            _ if status.is_success() => Ok(match value {
                Ok(value) => Outcome::Done(value),
                Err(err) => Outcome::Again(format!("a broken answer: {err}")),
            }),
            // Its key is no token of Discord, and nothing is over because it is not taken.
            StatusCode::UNAUTHORIZED if self.is_gate => Err(ReadError::Unavailable(
                "the host does not know this Space".to_owned(),
            )),
            _ => Err(refused(status, &value.unwrap_or_default(), call.is_open)),
        }
    }
}

/// No limit of Discord lasts as long, and a clock cannot count to every number.
const LONGEST_HOLD: Duration = Duration::from_secs(7 * 24 * 60 * 60);
const UNKNOWN_WEBHOOK: u64 = 10_015;

/// `is_open` is a request without the bot's token, so its refusal says nothing about that.
fn refused(status: StatusCode, body: &Value, is_open: bool) -> ReadError {
    let code = body["code"].as_u64().unwrap_or(0);
    match status {
        StatusCode::UNAUTHORIZED if is_open => ReadError::Webhook,
        StatusCode::NOT_FOUND if is_open && code == UNKNOWN_WEBHOOK => ReadError::Webhook,
        StatusCode::UNAUTHORIZED => ReadError::Token,
        StatusCode::FORBIDDEN => ReadError::Forbidden,
        StatusCode::NOT_FOUND => ReadError::NotFound,
        _ => ReadError::Refused {
            status: status.as_u16(),
            code,
        },
    }
}

/// The whole answer, or `None` when it has more than `most` bytes; the rest is not read then.
async fn body_of(
    mut answer: reqwest::Response,
    most: usize,
) -> Result<Option<Vec<u8>>, reqwest::Error> {
    let mut bytes = Vec::new();
    while let Some(part) = answer.chunk().await? {
        if bytes.len() + part.len() > most {
            return Ok(None);
        }
        bytes.extend_from_slice(&part);
    }
    Ok(Some(bytes))
}

/// Never shorter than asked: hammering a limit gets a bot blocked.
fn hold_for(seconds: f64) -> Duration {
    let wait = Duration::try_from_secs_f64(seconds.max(0.0) + 0.02);
    wait.unwrap_or(MAX_WAIT).min(LONGEST_HOLD)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn no_wait_is_longer_than_a_clock_can_count() {
        for seconds in [0.0, -1.0, 3600.0, 1e10, 1.8e19, 1e300, f64::MAX] {
            let until = std::time::Instant::now().checked_add(hold_for(seconds));
            assert!(until.is_some(), "{seconds}");
        }
        assert!(hold_for(3600.0) > Duration::from_secs(3600));
    }

    #[tokio::test]
    async fn an_answer_without_end_is_read_up_to_the_limit() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = format!("http://{}", listener.local_addr().unwrap());
        let endless = tokio::spawn(async move {
            let (mut to, _) = listener.accept().await.unwrap();
            let _ = to.read(&mut [0; 4096]).await;
            to.write_all(b"HTTP/1.1 200 OK\r\n\r\n").await.unwrap();
            let mut sent = 0;
            while sent < 512 << 20 && to.write_all(&[b' '; 1 << 16]).await.is_ok() {
                sent += 1 << 16;
            }
            sent
        });
        let answer = reqwest::get(address).await.unwrap();
        let body = body_of(answer, 1 << 20).await.unwrap();
        assert!(body.is_none(), "it read {:?} bytes", body.map(|b| b.len()));
        let sent = endless.await.unwrap();
        // What the two sockets hold is sent as well.
        assert!(sent < 64 << 20, "{sent}");
    }

    #[test]
    fn a_refused_webhook_is_not_a_refused_token() {
        let (none, gone) = (json!({}), json!({ "code": UNKNOWN_WEBHOOK }));
        let of = |status, body, is_open| refused(status, body, is_open);
        assert_eq!(
            of(StatusCode::UNAUTHORIZED, &none, true),
            ReadError::Webhook
        );
        assert_eq!(of(StatusCode::NOT_FOUND, &gone, true), ReadError::Webhook);
        assert_eq!(of(StatusCode::NOT_FOUND, &none, true), ReadError::NotFound);
        assert_eq!(of(StatusCode::UNAUTHORIZED, &none, false), ReadError::Token);
    }
}
