// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's limits per bucket, learned from the headers and never assumed.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use reqwest::header::HeaderMap;
use tokio::sync::{Mutex as Queue, OwnedMutexGuard};
use tokio::time::Instant;

/// What the last answer said about a bucket.
#[derive(Default)]
pub struct Bucket {
    remaining: Option<u64>,
    reset: Option<Instant>,
}

impl Bucket {
    /// Waits until the bucket has room.
    pub async fn room(&mut self) {
        if self.remaining == Some(0)
            && let Some(reset) = self.reset.take()
        {
            tokio::time::sleep_until(reset).await;
            self.remaining = None;
        }
    }

    pub fn learn(&mut self, headers: &HeaderMap) {
        self.remaining = number(headers, "x-ratelimit-remaining").map(|n| n as u64);
        self.reset = number(headers, "x-ratelimit-reset-after").and_then(after);
    }

    pub fn hold(&mut self, wait: Duration) {
        self.remaining = Some(0);
        self.reset = Some(Instant::now() + wait);
    }
}

fn after(seconds: f64) -> Option<Instant> {
    let wait = Duration::try_from_secs_f64(seconds).ok()?;
    Instant::now().checked_add(wait)
}

pub fn number(headers: &HeaderMap, name: &str) -> Option<f64> {
    headers.get(name)?.to_str().ok()?.trim().parse().ok()
}

/// One queue per bucket: requests that share a bucket go one after the other.
#[derive(Default)]
pub struct Buckets {
    of: Mutex<HashMap<String, Arc<Queue<Bucket>>>>,
    /// Routes that turned out to share a bucket with another route.
    names: Mutex<HashMap<String, String>>,
}

impl Buckets {
    pub async fn enter(&self, route: &Route) -> OwnedMutexGuard<Bucket> {
        let name = {
            let names = self.names.lock().expect("nothing panics under this lock");
            names
                .get(&route.shape)
                .map_or_else(|| route.shape.clone(), Clone::clone)
        };
        let queue = {
            let mut of = self.of.lock().expect("nothing panics under this lock");
            // Ten thousand threads leave ten thousand idle queues behind.
            if of.len() > 4096 {
                of.retain(|_, queue| Arc::strong_count(queue) > 1);
            }
            of.entry(format!("{name}:{}", route.major))
                .or_default()
                .clone()
        };
        queue.lock_owned().await
    }

    pub fn learn_name(&self, route: &Route, headers: &HeaderMap) {
        let Some(name) = headers
            .get("x-ratelimit-bucket")
            .and_then(|v| v.to_str().ok())
        else {
            return;
        };
        let mut names = self.names.lock().expect("nothing panics under this lock");
        if names.get(&route.shape).map(String::as_str) != Some(name) {
            names.insert(route.shape.clone(), name.to_owned());
        }
    }
}

/// A path without its ids, and the channel or server the limit counts for.
pub struct Route {
    shape: String,
    major: String,
}

impl Route {
    pub fn of(path: &str) -> Self {
        let mut shape = String::new();
        let mut major = String::new();
        for (at, part) in path.trim_matches('/').split('/').enumerate() {
            let is_id = part.bytes().all(|b| b.is_ascii_digit());
            if at == 1 && is_id {
                major = part.to_owned();
            }
            shape.push('/');
            shape.push_str(if is_id { "x" } else { part });
        }
        Self { shape, major }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_route_is_its_shape_and_its_channel() {
        let route = Route::of("/channels/12/messages/34");
        assert_eq!(
            (route.shape.as_str(), route.major.as_str()),
            ("/channels/x/messages/x", "12")
        );
        assert_eq!(Route::of("/users/@me").shape, "/users/@me");
    }

    #[tokio::test(start_paused = true)]
    async fn an_empty_bucket_waits_for_its_reset() {
        let mut headers = HeaderMap::new();
        headers.insert("x-ratelimit-remaining", "0".parse().unwrap());
        headers.insert("x-ratelimit-reset-after", "5.000".parse().unwrap());
        let mut bucket = Bucket::default();
        bucket.learn(&headers);
        let start = Instant::now();
        bucket.room().await;
        assert_eq!(start.elapsed(), Duration::from_secs(5));
        bucket.room().await;
        assert_eq!(start.elapsed(), Duration::from_secs(5));
    }
}
