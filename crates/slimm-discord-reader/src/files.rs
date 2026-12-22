// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files from Discord's file store. No bot limit applies there, and an address
//! is only followed to a host the configuration names.

use std::pin::Pin;

use futures_util::{Stream, TryStreamExt};
use reqwest::StatusCode;
use url::Url;

use crate::error::ReadError;

pub type Bytes = Pin<Box<dyn Stream<Item = Result<Vec<u8>, std::io::Error>> + Send>>;

pub struct FileStream {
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
        let client = crate::http::client().map_err(|e| ReadError::Unavailable(e.to_string()))?;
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
        match answer.status() {
            // An address that ran out answers 404 or 403.
            StatusCode::NOT_FOUND | StatusCode::FORBIDDEN | StatusCode::GONE => {
                Err(ReadError::NotFound)
            }
            status if status.is_success() => Ok(FileStream {
                length: answer.content_length(),
                bytes: Box::pin(
                    answer
                        .bytes_stream()
                        .map_ok(|chunk| chunk.to_vec())
                        .map_err(|err| std::io::Error::other(err.without_url())),
                ),
            }),
            status => Err(ReadError::Unavailable(format!("status {status}"))),
        }
    }
}
