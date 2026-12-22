// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's limits: a bucket of five per channel that refills one a second
//! (measured), separate per channel, and fifty requests a second over all.

use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use serde_json::json;

use crate::seed::mix;

#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// Requests a bucket holds, and how many come back per second.
    pub burst: f64,
    pub refill: f64,
    pub global: u32,
    /// Multiplies every rate, so a test does not wait for real seconds.
    pub speed: f64,
    pub off: bool,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            burst: 5.0,
            refill: 1.0,
            global: 50,
            speed: 1.0,
            off: false,
        }
    }
}

struct Bucket {
    tokens: f64,
    at: Instant,
}

#[derive(Default)]
struct Window {
    started: Option<Instant>,
    used: u32,
}

pub struct Gate {
    limits: Limits,
    buckets: Mutex<HashMap<String, Bucket>>,
    window: Mutex<Window>,
}

pub enum Verdict {
    Pass(HeaderMap),
    Refuse(Box<Response>),
}

impl Gate {
    pub fn new(limits: Limits) -> Self {
        Self {
            limits,
            buckets: Mutex::default(),
            window: Mutex::default(),
        }
    }

    pub fn take(&self, route: &str) -> Verdict {
        if self.limits.off {
            return Verdict::Pass(HeaderMap::new());
        }
        if let Some(wait) = self.over_global() {
            return Verdict::Refuse(Box::new(refusal(wait, None, "global")));
        }
        let rate = self.limits.refill * self.limits.speed;
        let mut buckets = self.buckets.lock().expect("no panic holds this");
        let now = Instant::now();
        let bucket = buckets.entry(route.to_owned()).or_insert(Bucket {
            tokens: self.limits.burst,
            at: now,
        });
        bucket.tokens =
            (bucket.tokens + (now - bucket.at).as_secs_f64() * rate).min(self.limits.burst);
        bucket.at = now;
        let short = bucket.tokens < 1.0;
        if !short {
            bucket.tokens -= 1.0;
        }
        let headers = self.headers(route, bucket.tokens, rate);
        if short {
            let wait = Duration::from_secs_f64((1.0 - bucket.tokens) / rate);
            return Verdict::Refuse(Box::new(refusal(wait, Some(headers), "user")));
        }
        Verdict::Pass(headers)
    }

    fn over_global(&self) -> Option<Duration> {
        let mut window = self.window.lock().expect("no panic holds this");
        let span = Duration::from_secs_f64(1.0 / self.limits.speed);
        let now = Instant::now();
        match window.started {
            Some(started) if now - started < span => {
                window.used += 1;
                (window.used > self.limits.global).then(|| span - (now - started))
            }
            _ => {
                *window = Window {
                    started: Some(now),
                    used: 1,
                };
                None
            }
        }
    }

    fn headers(&self, route: &str, tokens: f64, rate: f64) -> HeaderMap {
        let after = (self.limits.burst - tokens) / rate;
        let reset = crate::cdn::now_secs() as f64 + after;
        // The hash names the kind of route, not the channel, as on Discord.
        let template: Vec<u64> = route
            .split('/')
            .filter(|part| part.parse::<u64>().is_err())
            .flat_map(|part| part.bytes().map(u64::from))
            .collect();
        let mut headers = HeaderMap::new();
        for (name, value) in [
            ("x-ratelimit-limit", format!("{}", self.limits.burst as u64)),
            ("x-ratelimit-remaining", format!("{}", tokens as u64)),
            ("x-ratelimit-reset", format!("{reset:.3}")),
            ("x-ratelimit-reset-after", format!("{after:.3}")),
            ("x-ratelimit-bucket", format!("{:016x}", mix(&template))),
        ] {
            headers.insert(name, HeaderValue::from_str(&value).expect("plain ascii"));
        }
        headers
    }
}

fn refusal(wait: Duration, bucket: Option<HeaderMap>, scope: &'static str) -> Response {
    let seconds = wait.as_secs_f64().max(0.001);
    let body = json!({
        "message": "You are being rate limited.",
        "retry_after": seconds,
        "global": scope == "global",
    });
    let mut response = (StatusCode::TOO_MANY_REQUESTS, axum::Json(body)).into_response();
    let headers = response.headers_mut();
    headers.extend(bucket.unwrap_or_default());
    let whole = HeaderValue::from(seconds.ceil() as u64);
    headers.insert(header::RETRY_AFTER, whole);
    headers.insert("x-ratelimit-scope", HeaderValue::from_static(scope));
    if scope == "global" {
        headers.insert("x-ratelimit-global", HeaderValue::from_static("true"));
    }
    response
}
