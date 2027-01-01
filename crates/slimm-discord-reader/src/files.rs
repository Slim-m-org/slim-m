// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files from the file store of Discord or of another service. No bot limit applies there, and
//! an address is only followed to a host the configuration names.

use std::pin::Pin;
use std::time::Duration;

use futures_util::{Stream, TryStreamExt};
use reqwest::{StatusCode, header};
use url::Url;

use crate::error::ReadError;

/// How long to wait when the file store refuses without saying for how long.
const UNTOLD_WAIT: Duration = Duration::from_secs(5);
/// A longer one is no answer to rely on, and could not be added to a clock.
const LONGEST_WAIT: Duration = Duration::from_secs(86_400);

pub type Bytes = Pin<Box<dyn Stream<Item = Result<Vec<u8>, std::io::Error>> + Send>>;

pub struct FileStream {
    /// What the other side calls it, such as `image/png`.
    pub kind: Option<String>,
    pub length: Option<u64>,
    pub bytes: Bytes,
}

pub struct Files {
    client: reqwest::Client,
    /// `scheme://host[:port]` of every place files may come from.
    origins: Vec<String>,
}

impl Files {
    pub fn new(origins: &[String]) -> Result<Self, ReadError> {
        Self::with_agent(origins, crate::http::AGENT)
    }

    /// The same for another service, which is told who asks by another name.
    pub fn with_agent(origins: &[String], agent: &str) -> Result<Self, ReadError> {
        let client =
            crate::http::client_called(agent).map_err(|e| ReadError::Unavailable(e.to_string()))?;
        let origins = origins
            .iter()
            .filter_map(|origin| Some(Url::parse(origin).ok()?.origin().ascii_serialization()))
            .collect();
        Ok(Self { client, origins })
    }

    pub async fn open(&self, address: &str) -> Result<FileStream, ReadError> {
        let url = Url::parse(address).map_err(|_| ReadError::NotFound)?;
        if !self.origins.contains(&url.origin().ascii_serialization()) {
            return Err(ReadError::Forbidden);
        }
        let answer = self
            .client
            .get(url)
            .send()
            .await
            .map_err(|err| ReadError::Unavailable(err.without_url().to_string()))?;
        let wait = answer.headers().get(header::RETRY_AFTER);
        let wait = wait.and_then(|wait| wait.to_str().ok()?.trim().parse().ok());
        let wait = wait.map(|seconds| Duration::from_secs(seconds).min(LONGEST_WAIT));
        match (answer.status(), wait) {
            (StatusCode::TOO_MANY_REQUESTS, wait) => {
                Err(ReadError::Busy(wait.unwrap_or(UNTOLD_WAIT)))
            }
            (StatusCode::SERVICE_UNAVAILABLE, Some(wait)) => Err(ReadError::Busy(wait)),
            // An address that ran out answers 404 or 403.
            (StatusCode::NOT_FOUND | StatusCode::FORBIDDEN | StatusCode::GONE, _) => {
                Err(ReadError::NotFound)
            }
            // Asking for the same again would get the same answer.
            (status @ (StatusCode::BAD_REQUEST | StatusCode::UNSUPPORTED_MEDIA_TYPE), _) => {
                let status = status.as_u16();
                Err(ReadError::Refused { status, code: 0 })
            }
            // Nobody is sent to another place, and one who may not have it is sent to sign in.
            (status, _) if status.is_redirection() => Err(ReadError::NotFound),
            (status, _) if status.is_success() => Ok(FileStream {
                kind: answer
                    .headers()
                    .get(header::CONTENT_TYPE)
                    .and_then(|kind| Some(kind.to_str().ok()?.to_owned())),
                length: answer.content_length(),
                bytes: Box::pin(
                    answer
                        .bytes_stream()
                        .map_ok(|chunk| chunk.to_vec())
                        .map_err(|err| std::io::Error::other(err.without_url())),
                ),
            }),
            (status, _) => Err(ReadError::Unavailable(format!("status {status}"))),
        }
    }
}
