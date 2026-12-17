// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The headers a module's page is served under (decision 0149): an opaque origin that may reach
//! nothing but this server's own socket.

use axum::body::Bytes;
use axum::http::header::{
    self, CACHE_CONTROL, CONTENT_SECURITY_POLICY, CONTENT_TYPE, HeaderName, HeaderValue,
    REFERRER_POLICY, X_CONTENT_TYPE_OPTIONS,
};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};

use crate::http::transport_check::{Transport, classify};
use crate::ratelimit::RateLimiter;

const PERMISSIONS_POLICY: &str = "camera=(), microphone=(), geolocation=(), display-capture=(), \
usb=(), serial=(), hid=(), payment=(), clipboard-read=()";

/// A host with an optional port and nothing else, so it is safe to write into a header.
pub(super) fn valid_host(host: &str) -> bool {
    if host.is_empty() || host.len() > 255 {
        return false;
    }
    let (name_ok, port) = match host.strip_prefix('[') {
        Some(rest) => {
            let Some((inside, after)) = rest.split_once(']') else {
                return false;
            };
            let literal = !inside.is_empty()
                && inside
                    .bytes()
                    .all(|b| b.is_ascii_hexdigit() || b == b':' || b == b'.');
            let port = match after {
                "" => None,
                _ => match after.strip_prefix(':') {
                    Some(port) => Some(port),
                    None => return false,
                },
            };
            (literal, port)
        }
        None => {
            let (name, port) = match host.split_once(':') {
                Some((name, port)) => (name, Some(port)),
                None => (host, None),
            };
            let plain = !name.is_empty()
                && name
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'.');
            (plain, port)
        }
    };
    name_ok && port.is_none_or(valid_port)
}

fn valid_port(port: &str) -> bool {
    !port.is_empty()
        && port.len() <= 5
        && port.bytes().all(|b| b.is_ascii_digit())
        && port.parse::<u32>().is_ok_and(|n| n <= 65535)
}

/// The `ws://` or `wss://` origin of this request's host, by the same word on https the rest of the server takes.
pub(super) fn socket_origin(
    headers: &HeaderMap,
    peer: Option<std::net::SocketAddr>,
    limiter: &RateLimiter,
) -> Option<String> {
    let host = headers.get(header::HOST)?.to_str().ok()?;
    if !valid_host(host) {
        return None;
    }
    let scheme = match classify(headers, peer, limiter) {
        Transport::Https => "wss",
        _ => "ws",
    };
    Some(format!("{scheme}://{host}"))
}

pub(super) fn policy(origin: &str) -> String {
    format!(
        "sandbox allow-scripts allow-pointer-lock; default-src 'none'; \
script-src 'unsafe-inline' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src data: blob:; \
media-src data: blob:; font-src data:; worker-src blob:; connect-src {origin}; \
form-action 'none'; base-uri 'none'; webrtc 'block'"
    )
}

/// `html` under the page's headers, or 400 when the policy cannot be written for this request.
pub(super) fn respond(html: Bytes, origin: &str) -> Response {
    let Ok(csp) = HeaderValue::from_str(&policy(origin)) else {
        return StatusCode::BAD_REQUEST.into_response();
    };
    let mut response = (StatusCode::OK, html).into_response();
    let headers = response.headers_mut();
    headers.insert(
        CONTENT_TYPE,
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    headers.insert(CONTENT_SECURITY_POLICY, csp);
    headers.insert(
        HeaderName::from_static("permissions-policy"),
        HeaderValue::from_static(PERMISSIONS_POLICY),
    );
    headers.insert(REFERRER_POLICY, HeaderValue::from_static("no-referrer"));
    headers.insert(X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff"));
    headers.insert(
        HeaderName::from_static("cross-origin-resource-policy"),
        HeaderValue::from_static("cross-origin"),
    );
    headers.insert(
        CACHE_CONTROL,
        HeaderValue::from_static("public, max-age=31536000, immutable"),
    );
    response
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_plain_host_and_port_is_a_host() {
        for good in [
            "example.com",
            "a-b.example.com:8443",
            "127.0.0.1:8080",
            "localhost",
            "[::1]:8080",
            "[2001:db8::1]",
        ] {
            assert!(valid_host(good), "{good}");
        }
        for bad in [
            "",
            "a b",
            "a;b",
            "a'b",
            "example.com:",
            "example.com:99999",
            "example.com:80:80",
            "[::1",
            "[]",
            "exa/mple",
            "a\r\nb",
            "example.com:8x",
            "x,y",
            "[::1]x",
            "[zz]:80x",
        ] {
            assert!(!valid_host(bad), "{bad:?}");
        }
    }

    #[test]
    fn the_policy_names_the_socket_origin_and_nothing_else_to_reach() {
        let csp = policy("wss://slim.example");
        assert!(csp.starts_with("sandbox allow-scripts allow-pointer-lock; default-src 'none';"));
        assert!(csp.contains("connect-src wss://slim.example;"));
        assert!(csp.ends_with("webrtc 'block'"));
    }
}
