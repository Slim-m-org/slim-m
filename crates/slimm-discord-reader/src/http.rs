// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Requests to Discord: limits, waits and second tries in one place.

use std::time::Duration;

use reqwest::{Method, StatusCode, header};
use serde_json::Value;

use crate::error::ReadError;
use crate::fair::{Fair, Lane};
use crate::limits::{Buckets, Route, number};
use crate::reader::{Config, Token};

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
    buckets: Buckets,
    fair: Fair,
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
            token,
            buckets: Buckets::default(),
            fair: Fair::new(config.per_second),
        })
    }

    pub fn token(&self) -> &Token {
        &self.token
    }

    /// `path` may carry a query; only the part before it names the limit.
    pub async fn get(&self, lane: Lane, path: &str) -> Result<Value, ReadError> {
        self.send(Method::GET, lane, path, None).await
    }

    pub async fn send(
        &self,
        method: Method,
        lane: Lane,
        path: &str,
        body: Option<&Value>,
    ) -> Result<Value, ReadError> {
        let route = Route::of(path.split('?').next().unwrap_or(path));
        let mut failures = 0;
        loop {
            let mut bucket = self.buckets.enter(&route).await;
            bucket.room().await;
            self.fair.turn(lane).await;
            let why = match self.once(&method, path, body, &route, &mut bucket).await? {
                Outcome::Done(value) => return Ok(value),
                Outcome::Wait(wait) => {
                    bucket.hold(wait);
                    continue;
                }
                Outcome::Again(why) => why,
            };
            drop(bucket);
            failures += 1;
            if failures >= TRIES {
                return Err(ReadError::Unavailable(why));
            }
            let wait = Duration::from_millis(200) * 2u32.pow(failures.min(8));
            tokio::time::sleep(wait.min(MAX_WAIT)).await;
        }
    }

    async fn once(
        &self,
        method: &Method,
        path: &str,
        body: Option<&Value>,
        route: &Route,
        bucket: &mut crate::limits::Bucket,
    ) -> Result<Outcome, ReadError> {
        let mut request = self
            .client
            .request(method.clone(), format!("{}{path}", self.api))
            .header(header::AUTHORIZATION, self.token.header());
        if let Some(body) = body {
            request = request.json(body);
        }
        // `without_url` keeps ids out of logs that an error may reach.
        let answer = match request.send().await {
            Ok(answer) => answer,
            Err(err) => return Ok(Outcome::Again(err.without_url().to_string())),
        };
        let status = answer.status();
        let headers = answer.headers().clone();
        self.buckets.learn_name(route, &headers);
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
                // Never shorter than asked: hammering a limit gets a bot blocked.
                let wait = Duration::try_from_secs_f64(seconds.max(0.0) + 0.02).unwrap_or(MAX_WAIT);
                if global {
                    self.fair.hold(wait);
                }
                Ok(Outcome::Wait(wait))
            }
            _ if status.is_server_error() => Ok(Outcome::Again(format!("status {status}"))),
            _ if status == StatusCode::NO_CONTENT => Ok(Outcome::Done(Value::Null)),
            _ if status.is_success() => Ok(match value {
                Ok(value) => Outcome::Done(value),
                Err(err) => Outcome::Again(format!("a broken answer: {err}")),
            }),
            _ => Err(refused(status, &value.unwrap_or_default())),
        }
    }
}

fn refused(status: StatusCode, body: &Value) -> ReadError {
    match status {
        StatusCode::UNAUTHORIZED => ReadError::Token,
        StatusCode::FORBIDDEN => ReadError::Forbidden,
        StatusCode::NOT_FOUND => ReadError::NotFound,
        _ => ReadError::Refused {
            status: status.as_u16(),
            code: body["code"].as_u64().unwrap_or(0),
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

#[cfg(test)]
mod tests {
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
        let body = super::body_of(answer, 1 << 20).await.unwrap();
        assert!(body.is_none(), "it read {:?} bytes", body.map(|b| b.len()));
        let sent = endless.await.unwrap();
        // What the two sockets hold is sent as well.
        assert!(sent < 64 << 20, "{sent}");
    }
}
