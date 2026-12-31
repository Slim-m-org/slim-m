// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The small self-contained HTML pages a browser tab gets from the server: one
//! card on a plain background, light or dark, with no external requests.

use axum::extract::FromRequestParts;
use axum::http::request::Parts;
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{Html, IntoResponse, Response};

use super::AppState;
use super::error::ApiError;
use super::extract::RateLimited;

/// Inline script and style only, and nothing may frame or leak the code.
const CSP: &str = "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; \
                   script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; \
                   form-action 'none'; frame-ancestors 'none'";

/// Answers `html` under the page headers: the policy above, no referrer and no caching.
pub(super) fn respond(status: StatusCode, html: String) -> Response {
    let mut response = (status, Html(html)).into_response();
    let headers = response.headers_mut();
    headers.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(CSP),
    );
    headers.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("no-referrer"),
    );
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

/// [`RateLimited`] for a route a person opens in a browser: a refusal is a page, not JSON.
pub(super) struct PageRateLimited<const C: u8>;

impl<const C: u8> FromRequestParts<AppState> for PageRateLimited<C> {
    type Rejection = Response;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &AppState,
    ) -> Result<Self, Self::Rejection> {
        match RateLimited::<C>::from_request_parts(parts, state).await {
            Ok(_) => Ok(Self),
            Err(ApiError::RateLimited {
                retry_after_seconds,
            }) => Err(too_many(retry_after_seconds)),
            Err(other) => Err(other.into_response()),
        }
    }
}

fn too_many(retry_after_seconds: u64) -> Response {
    let page = shell(
        "Try again in a moment - slim-m",
        "<h1>Too many people at once.</h1><p class=\"muted\">Try again in a moment.</p>",
        "",
    );
    let mut response = respond(StatusCode::TOO_MANY_REQUESTS, page);
    response
        .headers_mut()
        .insert(header::RETRY_AFTER, HeaderValue::from(retry_after_seconds));
    response
}

pub(super) fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

pub(super) fn percent_encode(text: &str) -> String {
    text.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                (b as char).to_string()
            }
            b => format!("%{b:02X}"),
        })
        .collect()
}

/// The colours and corners of the app, from `app_tokens.dart` and `app_metrics.dart`.
const STYLE: &str = "\
:root{color-scheme:light dark;--bg:#f7f8f9;--card:#fff;--text:#1b1e22;--muted:#5b6169;\
--line:#dce0e5;--edge:#858a8f;--accent:#1b6f91;--on-accent:#fff}\
@media(prefers-color-scheme:dark){:root{--bg:#17191c;--card:#1f2226;--text:#ecedef;\
--muted:#a7aeb6;--line:#2e333a;--edge:#6c757e;--accent:#58b4d8;--on-accent:#070e12}}\
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;\
padding:16px;background:var(--bg);color:var(--text);\
font:16px/1.5 system-ui,-apple-system,Segoe UI,Roboto,sans-serif}\
.page{width:100%;max-width:400px}main{background:var(--card);border:1px solid var(--line);\
border-radius:16px;padding:32px 24px;text-align:center;overflow-wrap:anywhere}\
.icon{width:72px;height:72px;border-radius:18px;object-fit:cover;margin:0 auto 16px;display:block}\
.banner{display:block;width:calc(100% + 48px);height:auto;aspect-ratio:3/1;object-fit:cover;\
margin:-32px -24px 20px;border-radius:15px 15px 0 0;background:var(--line)}\
.banner+.icon{position:relative;margin-top:-56px;background:var(--card);outline:4px solid var(--card)}\
.letter{display:grid;place-items:center;background:var(--accent);color:var(--on-accent);\
font-size:32px;font-weight:600}\
h1{font-size:22px;line-height:1.3;margin:0 0 4px}p{margin:0}.muted{color:var(--muted);font-size:14px}\
a.btn{display:block;padding:12px 8px;border-radius:6px;border:1px solid var(--edge);\
color:var(--text);text-decoration:none;font-weight:600}\
a.primary{background:var(--accent);border-color:var(--accent);color:var(--on-accent)}\
.open{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin-top:24px}\
@media(max-width:350px){.open{grid-template-columns:1fr}}\
.open :only-child,[data-web=no] #app{grid-column:1/-1}[data-web=no] :is(#web,.if-web){display:none}\
:root:not([data-web]) :is(#web,.if-web){visibility:hidden}\
@media(scripting:none){#app{grid-column:1/-1}:is(#web,.if-web){display:none}}\
.only-app{display:none;margin-top:12px;visibility:hidden}[data-asked] .only-app{display:block}\
[data-web=no] .only-app{visibility:visible}\
.nothing{margin-top:12px}.nothing p{transition:opacity .2s}.nothing a{padding:4px 2px;color:inherit;white-space:nowrap}\
[data-opens=quiet] .nothing p{visibility:hidden;opacity:0}.nothing+.systems{margin-top:8px}\
button.btn{width:100%;padding:12px 16px;border-radius:6px;border:1px solid var(--edge);\
background:transparent;color:var(--text);font:inherit;font-weight:600;cursor:pointer}\
a.btn:focus-visible,button.btn:focus-visible{outline:2px solid var(--accent);outline-offset:2px}\
.code{margin:12px 0;padding:12px 16px;border:1px solid var(--line);border-radius:6px;\
font:600 15px/1.4 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;\
overflow-wrap:anywhere;user-select:all}\
.brand{display:flex;gap:6px;align-items:center;justify-content:center;margin-top:16px;\
color:var(--muted);font-size:14px;font-weight:600}.brand svg{width:16px;height:16px;color:var(--accent)}\
[hidden]{display:none!important}.foot{margin-top:20px}.foot a{color:var(--muted)}\
.note{margin-top:8px}.get{margin-top:16px}.note a{display:inline-block;padding:2px 4px;color:var(--muted)}\
.systems{display:flex;justify-content:center;gap:4px;margin-top:20px}\
.systems a{position:relative;display:grid;place-items:center;width:44px;height:44px;\
border-radius:8px;color:var(--muted)}.systems svg{width:22px;height:22px;fill:currentColor}\
.systems .own,.systems a:hover,.systems a:focus-visible{color:var(--text)}\
.systems .own{border:1px solid var(--line)}.systems a:hover{background:var(--line)}\
.systems a:focus-visible{outline:2px solid var(--accent);outline-offset:2px}\
.systems a::after{content:attr(data-name);position:absolute;bottom:100%;left:50%;\
transform:translateX(-50%);margin-bottom:6px;padding:4px 8px;border-radius:6px;\
background:var(--text);color:var(--card);font-size:13px;line-height:1.4;white-space:nowrap;\
opacity:0;visibility:hidden;pointer-events:none}\
.systems a:last-child::after{left:auto;right:0;transform:none}\
.systems a:hover::after,.systems a:focus-visible::after{opacity:1;visibility:visible}\
.on-touch{display:none}\
@media(any-pointer:coarse){nav.on-mouse,.on-mouse{display:none}.on-touch{display:block}a.on-touch{display:inline}}\
@media(pointer:coarse){.nothing~.get{display:none}}";

/// The mark of the site and the app, so that the next page is recognised.
const BRAND: &str = "<div class=\"brand\"><svg viewBox=\"4 4 24 24\" fill=\"currentColor\" \
aria-hidden=\"true\"><circle cx=\"9\" cy=\"9\" r=\"3.2\"/><circle cx=\"21\" cy=\"9\" r=\"3.2\"/>\
<circle cx=\"9\" cy=\"21\" r=\"3.2\"/><rect x=\"15\" y=\"15\" width=\"11\" height=\"11\" rx=\"3.5\"/>\
</svg>slim-m</div>";

pub(super) fn shell(title: &str, inner: &str, script: &str) -> String {
    format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">\
         <meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\
         <meta name=\"robots\" content=\"noindex\"><title>{title}</title>\
         <style>{STYLE}</style></head><body><div class=\"page\"><main>{inner}</main>{BRAND}</div>{script}</body></html>",
        title = escape(title),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn colours(name: &str) -> Vec<[f64; 3]> {
        STYLE
            .split(&format!("--{name}:#"))
            .skip(1)
            .map(|rest| {
                let hex: String = rest.chars().take_while(char::is_ascii_hexdigit).collect();
                let wide: String = match hex.len() {
                    3 => hex.chars().flat_map(|c| [c, c]).collect(),
                    _ => hex,
                };
                [0, 2, 4].map(|at| {
                    let part = u8::from_str_radix(&wide[at..at + 2], 16).expect("a colour");
                    let part = f64::from(part) / 255.0;
                    if part <= 0.03928 {
                        part / 12.92
                    } else {
                        ((part + 0.055) / 1.055).powf(2.4)
                    }
                })
            })
            .collect()
    }

    fn contrast(a: [f64; 3], b: [f64; 3]) -> f64 {
        let light = |c: [f64; 3]| 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] + 0.05;
        let (a, b) = (light(a), light(b));
        a.max(b) / a.min(b)
    }

    #[test]
    fn text_is_readable_and_a_button_has_an_edge_in_light_and_dark() {
        for (text, ground, least) in [
            ("on-accent", "accent", 4.5),
            ("text", "card", 4.5),
            ("muted", "card", 4.5),
            ("muted", "bg", 4.5),
            ("edge", "card", 3.0),
        ] {
            let pairs: Vec<_> = colours(text).into_iter().zip(colours(ground)).collect();
            assert_eq!(pairs.len(), 2, "{text} on {ground}, light and dark");
            for (text_colour, ground_colour) in pairs {
                let ratio = contrast(text_colour, ground_colour);
                assert!(ratio >= least, "{text} on {ground}: {ratio:.2}");
            }
        }
        assert_eq!(STYLE.matches("border:1px solid var(--edge)").count(), 2);
    }
}
