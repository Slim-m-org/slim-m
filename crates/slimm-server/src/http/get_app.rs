// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /get/{system}`: sends a visitor to the one file of the newest client
//! release that their system needs.
//!
//! A release list cannot do this: GitHub's search answers with an ancient
//! release, its "latest" one can be a server release with no installers, and
//! the right release page holds a dozen files.
//!
//! The only outbound request is the public release list, sent with nothing
//! about the visitor, kept for a while and made once however many ask. Once an
//! answer is known nobody waits for GitHub again: an old one is served while a
//! newer one is fetched.

mod release;
mod system;
#[cfg(test)]
mod tests;

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use axum::Router;
use axum::extract::{Path, State};
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use reqwest::redirect::Policy;
use tokio::sync::OwnedMutexGuard;
use tokio::task::JoinHandle;

use super::AppState;
use super::error::ApiError;
use super::extract::READ;
use super::page_shell::PageRateLimited;
use crate::lazy_client::LazyClient;
use crate::net_guard::{GuardResolver, read_capped};
use release::Downloads;
pub(super) use system::{System, Visitor, visitor};

const API_URL: &str = "https://api.github.com/repos/Slim-m-org/slim-m/releases?per_page=30";
/// Where someone goes when no release list was ever read.
const FALLBACK_URL: &str = "https://github.com/Slim-m-org/slim-m/releases";
const USER_AGENT: &str = "slimm-get-app/1.0 (+https://github.com/Slim-m-org/slim-m)";

const KEEP: Duration = Duration::from_secs(15 * 60);
/// GitHub allows 60 anonymous requests an hour, so an outage is not asked about per visitor.
const KEEP_FAILED: Duration = Duration::from_secs(2 * 60);
const TOTAL_TIMEOUT: Duration = Duration::from_secs(5);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
/// Thirty releases are about 540 KB.
const MAX_LIST_BYTES: usize = 4 * 1024 * 1024;

pub(super) fn routes() -> Router<AppState> {
    Router::new().route("/get/{system}", get(download))
}

async fn download(
    _limited: PageRateLimited<READ>,
    Path(system): Path<String>,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    let system = System::from_slug(&system).ok_or(ApiError::NotFound("no such download"))?;
    let url = state.client_downloads.url(system).await;
    let location = HeaderValue::try_from(url).map_err(|_| ApiError::Unavailable)?;
    Ok((
        StatusCode::FOUND,
        [
            (header::LOCATION, location),
            (header::CACHE_CONTROL, HeaderValue::from_static("no-store")),
            (
                header::REFERRER_POLICY,
                HeaderValue::from_static("no-referrer"),
            ),
        ],
    )
        .into_response())
}

/// The newest client downloads, shared by every request and cheap to clone.
#[derive(Clone)]
pub struct ClientDownloads {
    inner: Option<Arc<Source>>,
}

struct Source {
    client: LazyClient,
    url: String,
    keep: Duration,
    keep_failed: Duration,
    kept: Mutex<Option<Kept>>,
    refresh: Arc<tokio::sync::Mutex<()>>,
}

struct Kept {
    until: Instant,
    downloads: Downloads,
}

impl ClientDownloads {
    pub fn new() -> Self {
        Self::with(API_URL.to_owned(), false, KEEP, KEEP_FAILED)
    }

    /// Never asks anybody and always answers the fallback, for tests that do not care.
    pub fn disabled() -> Self {
        Self { inner: None }
    }

    /// Reads the list from a loopback stand-in, keeping every answer and failure for `keep`.
    pub fn for_test(url: &str, keep: Duration) -> Self {
        Self::with(url.to_owned(), true, keep, keep)
    }

    fn with(url: String, allow_private: bool, keep: Duration, keep_failed: Duration) -> Self {
        let build = move || {
            reqwest::Client::builder()
                .dns_resolver(Arc::new(GuardResolver { allow_private }))
                // A proxy would do the DNS lookup the guard exists to check (issue 2111).
                .no_proxy()
                .redirect(Policy::none())
                .timeout(TOTAL_TIMEOUT)
                .connect_timeout(CONNECT_TIMEOUT)
                .user_agent(USER_AGENT)
                .build()
                .expect("a client with no unusual TLS config always builds")
        };
        let client = LazyClient::new(build);
        Self {
            inner: Some(Arc::new(Source {
                client,
                url,
                keep,
                keep_failed,
                kept: Mutex::new(None),
                refresh: Arc::default(),
            })),
        }
    }

    async fn url(&self, system: System) -> String {
        let downloads = match &self.inner {
            Some(source) => Source::downloads(source).await,
            None => Downloads::default(),
        };
        downloads.url(system).unwrap_or(FALLBACK_URL).to_owned()
    }
}

impl Default for ClientDownloads {
    fn default() -> Self {
        Self::new()
    }
}

impl Source {
    async fn downloads(source: &Arc<Self>) -> Downloads {
        if let Some(downloads) = source.fresh() {
            return downloads;
        }
        if let Some(old) = source.known() {
            if let Ok(gate) = source.refresh.clone().try_lock_owned() {
                drop(Self::refresh_behind(source, gate));
            }
            return old;
        }
        let gate = source.refresh.clone().lock_owned().await;
        if let Some(downloads) = source.fresh() {
            return downloads;
        }
        Self::refresh_behind(source, gate).await.unwrap_or_default()
    }

    /// A task of its own, so the request is finished whether or not anybody is still waiting.
    fn refresh_behind(source: &Arc<Self>, gate: OwnedMutexGuard<()>) -> JoinHandle<Downloads> {
        let source = source.clone();
        crate::blocking::detached(async move {
            // Another refresh may have ended between the caller's look and its taking the gate.
            let downloads = match source.fresh() {
                Some(downloads) => downloads,
                None => source.refresh().await,
            };
            drop(gate);
            downloads
        })
    }

    fn fresh(&self) -> Option<Downloads> {
        self.kept()
            .as_ref()
            .filter(|kept| Instant::now() < kept.until)
            .map(|kept| kept.downloads.clone())
    }

    /// The last answer however old, unless all it records is that asking failed.
    fn known(&self) -> Option<Downloads> {
        self.kept()
            .as_ref()
            .filter(|kept| kept.downloads != Downloads::default())
            .map(|kept| kept.downloads.clone())
    }

    fn kept(&self) -> MutexGuard<'_, Option<Kept>> {
        self.kept.lock().unwrap_or_else(PoisonError::into_inner)
    }

    async fn refresh(&self) -> Downloads {
        let fetched = self.fetch().await;
        let keep = if fetched.is_some() {
            self.keep
        } else {
            self.keep_failed
        };
        let mut kept = self.kept();
        let before = kept.take().map(|kept| kept.downloads).unwrap_or_default();
        let downloads = match fetched {
            Some(found) => found.or(before),
            None => before,
        };
        *kept = Some(Kept {
            until: Instant::now() + keep,
            downloads: downloads.clone(),
        });
        downloads
    }

    async fn fetch(&self) -> Option<Downloads> {
        let answer = self
            .client
            .get(&self.url)
            .header(header::ACCEPT, "application/vnd.github+json")
            .send()
            .await;
        let response = match answer {
            Ok(response) if response.status() == StatusCode::OK => response,
            Ok(response) => {
                tracing::warn!(status = %response.status(), "release list refused");
                return None;
            }
            Err(error) => {
                tracing::warn!(%error, "release list unreachable");
                return None;
            }
        };
        let body = read_capped(response, MAX_LIST_BYTES).await.ok()?;
        Downloads::from_list(&body)
    }
}
