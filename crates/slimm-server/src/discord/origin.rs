// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The address a bot reached this server at, for the links it is handed back.

use axum::http::HeaderMap;
use axum::http::header::HOST;

/// Scheme and host, as the caller sees them. It only ever goes back to that caller.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Origin {
    secure: bool,
    /// A proxy said it was plain http; saying nothing does not count.
    plain: bool,
    host: String,
}

impl Origin {
    pub(crate) fn of(headers: &HeaderMap) -> Self {
        let text = |name: &str| headers.get(name).and_then(|value| value.to_str().ok());
        let first = |list: &str| list.split(',').next().unwrap_or_default().trim().to_owned();
        let proto = text("x-forwarded-proto").map(first);
        Self {
            secure: proto.as_deref() == Some("https"),
            plain: proto.as_deref() == Some("http"),
            host: text(HOST.as_str()).unwrap_or("localhost").to_owned(),
        }
    }

    /// `path` starts with a slash.
    pub(crate) fn http(&self, path: &str) -> String {
        let scheme = if self.secure { "https" } else { "http" };
        format!("{scheme}://{}{path}", self.host)
    }

    /// Where a voice connection goes: host and port, as Discord hands it out, and some programs
    /// cut at the last colon. Libraries put `wss://` in front of it themselves, so 443 unless
    /// the host names a port or a proxy said it was plain http.
    pub(crate) fn voice(&self) -> String {
        let after_address = self.host.rsplit(']').next().unwrap_or_default();
        match after_address.contains(':') {
            true => self.host.clone(),
            false => format!("{}:{}", self.host, if self.plain { 80 } else { 443 }),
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
    fn a_voice_address_always_has_a_port() {
        let voice = |host: &str, proto: Option<&str>| {
            let mut headers = HeaderMap::new();
            headers.insert(HOST, host.parse().unwrap());
            if let Some(proto) = proto {
                headers.insert("x-forwarded-proto", proto.parse().unwrap());
            }
            Origin::of(&headers).voice()
        };
        assert_eq!(voice("chat.example.org", None), "chat.example.org:443");
        assert_eq!(
            voice("chat.example.org", Some("https")),
            "chat.example.org:443"
        );
        assert_eq!(
            voice("chat.example.org", Some("http")),
            "chat.example.org:80"
        );
        assert_eq!(
            voice("chat.example.org:8443", Some("http")),
            "chat.example.org:8443"
        );
        assert_eq!(voice("[2001:db8::1]", None), "[2001:db8::1]:443");
        assert_eq!(voice("[2001:db8::1]:8080", None), "[2001:db8::1]:8080");
    }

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
