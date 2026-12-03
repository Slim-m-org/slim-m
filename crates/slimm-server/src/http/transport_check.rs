// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells https requests from plain-http ones and acts on the difference.
//!
//! The server itself only speaks plain http, so "did this arrive over https" is the trusted
//! reverse proxy's word (`X-Forwarded-Proto`), counted from the right like `X-Forwarded-For`
//! and believed only from a peer in `SLIMM_TRUSTED_PROXIES`. An https response carries HSTS;
//! a plain request from outside the local network is logged and shown to admins as an alert.

use std::net::{IpAddr, SocketAddr};

use axum::extract::{ConnectInfo, Request, State};
use axum::http::header::{HOST, HeaderMap, HeaderValue, STRICT_TRANSPORT_SECURITY};
use axum::middleware::Next;
use axum::response::Response;

use crate::admin_alerts::plain_http::SIGHTING;
use crate::net_guard::is_local_network;
use crate::ratelimit::RateLimiter;
use crate::state::AppState;
use crate::store::now_ms;

/// Six months: long enough to matter, short enough to undo a mistake. No preload, no subdomains.
const HSTS: &str = "max-age=15552000";

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub(super) enum Transport {
    Https,
    Plain { client: IpAddr },
    Unknown,
}

pub(super) fn classify(
    headers: &HeaderMap,
    peer: Option<SocketAddr>,
    limiter: &RateLimiter,
) -> Transport {
    let Some(peer) = peer.map(|addr| addr.ip()) else {
        return Transport::Unknown;
    };
    let hops = limiter.trusted_hops();
    if hops == 0 || !limiter.trusted_proxies().trusts(peer) {
        return Transport::Plain { client: peer };
    }
    match forwarded_proto(headers, hops).as_deref() {
        Some("https") => Transport::Https,
        Some("http") => Transport::Plain {
            client: forwarded_for_ip(headers, hops).unwrap_or(peer),
        },
        _ => Transport::Unknown,
    }
}

fn forwarded_proto(headers: &HeaderMap, hops: usize) -> Option<String> {
    let value = headers.get("x-forwarded-proto")?.to_str().ok()?;
    let entries: Vec<&str> = value
        .split(',')
        .map(str::trim)
        .filter(|e| !e.is_empty())
        .collect();
    let index = entries.len().saturating_sub(hops);
    entries.get(index).map(|e| e.to_ascii_lowercase())
}

fn forwarded_for_ip(headers: &HeaderMap, hops: usize) -> Option<IpAddr> {
    let value = headers.get("x-forwarded-for")?.to_str().ok()?;
    let entries: Vec<&str> = value
        .split(',')
        .map(str::trim)
        .filter(|e| !e.is_empty())
        .collect();
    let index = entries.len().checked_sub(hops)?;
    entries.get(index)?.parse().ok()
}

/// Whether the request was addressed to a host that only resolves on a local network.
fn addressed_locally(headers: &HeaderMap) -> bool {
    let Some(host) = headers.get(HOST).and_then(|h| h.to_str().ok()) else {
        return false;
    };
    match url::Url::parse(&format!("http://{host}"))
        .ok()
        .and_then(|u| u.host().map(|h| h.to_owned()))
    {
        Some(url::Host::Domain(name)) => crate::sidecar_url::is_local_name(&name),
        Some(url::Host::Ipv4(ip)) => is_local_network(IpAddr::V4(ip)),
        Some(url::Host::Ipv6(ip)) => is_local_network(IpAddr::V6(ip)),
        None => false,
    }
}

/// True for a plain-http request from outside the local network.
pub(super) fn is_exposed(transport: Transport, headers: &HeaderMap) -> bool {
    matches!(transport, Transport::Plain { client } if !is_local_network(client))
        && !addressed_locally(headers)
}

pub(super) async fn observe(
    State(state): State<AppState>,
    request: Request,
    next: Next,
) -> Response {
    let peer = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|ConnectInfo(addr)| *addr);
    let transport = classify(request.headers(), peer, &state.limiter);
    if is_exposed(transport, request.headers()) && SIGHTING.record(now_ms()) {
        tracing::warn!(
            ?transport,
            "a caller outside the local network reached the server over plain http; serve it over https behind a reverse proxy and set SLIMM_TRUST_PROXY_HOPS"
        );
    }
    let mut response = next.run(request).await;
    if transport == Transport::Https {
        response
            .headers_mut()
            .entry(STRICT_TRANSPORT_SECURITY)
            .or_insert(HeaderValue::from_static(HSTS));
    }
    response
}
