// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The address a bot reached this server at, for the links it is handed back.

use axum::http::HeaderMap;
use axum::http::header::HOST;

/// Scheme and host, as the caller sees them. It only ever goes back to that caller.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Origin {
    secure: bool,
    host: String,
}

impl Origin {
    pub(crate) fn of(headers: &HeaderMap) -> Self {
        let text = |name: &str| headers.get(name).and_then(|value| value.to_str().ok());
        let first = |list: &str| list.split(',').next().unwrap_or_default().trim().to_owned();
        Self {
            secure: text("x-forwarded-proto").map(first).as_deref() == Some("https"),
            host: text(HOST.as_str()).unwrap_or("localhost").to_owned(),
        }
    }

    /// `path` starts with a slash.
    pub(crate) fn http(&self, path: &str) -> String {
        let scheme = if self.secure { "https" } else { "http" };
        format!("{scheme}://{}{path}", self.host)
    }

    /// Where a voice connection goes. Libraries put `wss://` in front of it themselves.
    pub(crate) fn voice(&self) -> String {
        format!("{}/gateway/voice", self.host)
    }

    /// The host without its port.
    pub(crate) fn name(&self) -> &str {
        match self.host.rsplit_once(':') {
            Some((name, port)) if port.bytes().all(|one| one.is_ascii_digit()) => name,
            _ => &self.host,
        }
    }

    pub(crate) fn socket(&self) -> String {
        let scheme = if self.secure { "wss" } else { "ws" };
        format!("{scheme}://{}/gateway", self.host)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_proxy_says_whether_it_was_https() {
        let mut headers = HeaderMap::new();
        headers.insert(HOST, "chat.example.org".parse().unwrap());
        assert_eq!(
            Origin::of(&headers).socket(),
            "ws://chat.example.org/gateway"
        );
        headers.insert("x-forwarded-proto", "https, http".parse().unwrap());
        assert_eq!(
            Origin::of(&headers).http("/cdn/x"),
            "https://chat.example.org/cdn/x"
        );
    }
}
