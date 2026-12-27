// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pages, in the look of the ones a Space shows. No frame, no outside request, and one
//! line of script that goes back to the Space.

use axum::http::{HeaderValue, StatusCode, header};
use axum::response::{Html, IntoResponse, Response};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use sha2::{Digest as _, Sha256};

use crate::service::Service;
use crate::space::Space;
use crate::visit::Visit;

/// The colours and corners of the app, as in the server's `page_shell.rs`.
const STYLE: &str = "\
:root{color-scheme:light dark;--bg:#f7f8f9;--card:#fff;--text:#1b1e22;--muted:#5b6169;\
--line:#dce0e5;--accent:#1b6f91;--on-accent:#fff}\
@media(prefers-color-scheme:dark){:root{--bg:#17191c;--card:#1f2226;--text:#ecedef;\
--muted:#a7aeb6;--line:#2e333a;--accent:#58b4d8;--on-accent:#070e12}}\
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;\
padding:16px;background:var(--bg);color:var(--text);\
font:16px/1.5 system-ui,-apple-system,Segoe UI,Roboto,sans-serif}\
.page{width:100%;max-width:400px}main{background:var(--card);border:1px solid var(--line);\
border-radius:16px;padding:32px 24px;text-align:center;overflow-wrap:anywhere}\
h1{font-size:22px;line-height:1.3;margin:0 0 12px}p{margin:0 0 8px}\
.muted{color:var(--muted);font-size:14px}\
.space{margin:0 0 12px;padding:12px 16px;border:1px solid var(--line);border-radius:6px;\
font:17px/1.4 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;color:var(--muted)}\
.space strong{color:var(--text)}\
.actions{display:grid;gap:12px;margin:24px 0 0}\
.btn{display:block;width:100%;padding:12px 16px;border-radius:6px;border:1px solid var(--line);\
background:transparent;color:var(--text);font:inherit;font-weight:600;text-decoration:none;cursor:pointer}\
.primary{background:var(--accent);border-color:var(--accent);color:var(--on-accent)}\
.btn:focus-visible,a:focus-visible{outline:2px solid var(--accent);outline-offset:2px}\
.foot{margin:20px 0 0}.foot a{color:var(--muted)}\
.brand{display:flex;gap:6px;align-items:center;justify-content:center;margin-top:16px;\
color:var(--muted);font-size:14px;font-weight:600}.brand svg{width:16px;height:16px;color:var(--accent)}";

const BRAND: &str = "<div class=\"brand\"><svg viewBox=\"4 4 24 24\" fill=\"currentColor\" \
aria-hidden=\"true\"><circle cx=\"9\" cy=\"9\" r=\"3.2\"/><circle cx=\"21\" cy=\"9\" r=\"3.2\"/>\
<circle cx=\"9\" cy=\"21\" r=\"3.2\"/><rect x=\"15\" y=\"15\" width=\"11\" height=\"11\" rx=\"3.5\"/>\
</svg>slim-m</div>";

/// What the portal is, in the words the applications at Discord and Slack use too.
pub const ABOUT: &str = "slim-m is a group chat. This page confirms that a Discord or Slack \
account is yours, so that your own old messages can be put under your name. It cannot read or \
send messages, and it stores nothing about you. slim-m does not belong to Discord or Slack.";

/// For whoever comes while a service wants no questions.
pub fn try_again_in(seconds: u64) -> String {
    let when = match seconds.div_ceil(60) {
        1 => "a minute".to_owned(),
        minutes => format!("{minutes} minutes"),
    };
    format!(
        "Too many people sign in there right now. Try again from slim-m in {when}, or pick \
         \"This was me\" on the profile of your old name there. An administrator then confirms it."
    )
}

/// For whoever cannot sign in.
pub const OTHER_WAY: &str = "You can try again later from slim-m, or pick \"This was me\" on the \
profile of your old name there. An administrator then confirms it.";

fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#39;")
}

/// The headers every answer of the portal has; `form_to` is where a form may lead, and
/// `script` which script runs.
pub fn guard(response: &mut Response, form_to: &str, script: &str) {
    let policy = format!(
        "default-src 'none'; style-src 'unsafe-inline'; script-src {script}; base-uri 'none'; \
         form-action {form_to}; frame-ancestors 'none'"
    );
    let policy = HeaderValue::from_str(&policy)
        .unwrap_or_else(|_| HeaderValue::from_static("default-src 'none'"));
    let headers = response.headers_mut();
    headers.insert(header::CONTENT_SECURITY_POLICY, policy);
    for (name, value) in [
        (header::X_FRAME_OPTIONS, "DENY"),
        (header::REFERRER_POLICY, "no-referrer"),
        (header::CACHE_CONTROL, "no-store"),
        (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (header::STRICT_TRANSPORT_SECURITY, "max-age=31536000"),
    ] {
        headers.insert(name, HeaderValue::from_static(value));
    }
}

/// The address with the part in bold that somebody had to register.
fn address(space: &Space) -> String {
    let (before, rest) = space.shown.split_at(space.owned.start);
    let (owned, after) = rest.split_at(space.owned.len());
    let [before, owned, after] = [before, owned, after].map(escape);
    format!("<p class=\"space\">{before}<strong>{owned}</strong>{after}</p>")
}

fn shell(
    status: StatusCode,
    (title, inner): (&str, &str),
    (form_to, script): (&str, &str),
) -> Response {
    let page = format!(
        "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">\
         <meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\
         <meta name=\"robots\" content=\"noindex\"><title>{title} - slim-m</title>\
         <style>{STYLE}</style></head><body><div class=\"page\"><main>{inner}</main>{BRAND}</div>\
         </body></html>"
    );
    let mut response = (status, Html(page)).into_response();
    guard(&mut response, form_to, script);
    response
}

/// No form and no script.
const NOTHING: (&str, &str) = ("'none'", "'none'");

/// A page that only says something. The words are ours, never the visitor's.
pub fn words(status: StatusCode, title: &str, text: &str) -> Response {
    let inner = format!("<h1>{title}</h1><p class=\"muted\">{text}</p>");
    shell(status, (title, &inner), NOTHING)
}

/// The one question of the portal. A form's policy covers every redirect after it,
/// so it names the service and the Space as well.
pub fn question(
    service: Service,
    space: &Space,
    (visit, cancel): (&str, &str),
    (privacy, service_at): (&str, &str),
) -> Response {
    let (label, told) = (service.label(), service.told());
    let title = format!("Confirm your {label} account?");
    let inner = format!(
        "<h1>{title}</h1>\
         {shown}\
         <p>gets {told}, so that your own old messages can be put under your name there.</p>\
         <p class=\"muted\">This cannot read or send messages, and it stores nothing about you. \
         Go on only if you just started this in slim-m and know the address above.</p>\
         <form class=\"actions\" method=\"post\" action=\"/go\">\
         <input type=\"hidden\" name=\"visit\" value=\"{visit}\">\
         <button class=\"btn primary\" type=\"submit\">Sign in with {label}</button>\
         <a class=\"btn\" href=\"{cancel}\">Cancel</a></form>\
         <p class=\"muted foot\">slim-m is a group chat and does not belong to {label}. \
         <a href=\"{privacy}\">Privacy</a></p>",
        shown = address(space),
        visit = escape(visit),
        cancel = escape(cancel),
        privacy = escape(privacy),
    );
    let form_to = format!("'self' {service_at} {}", space.origin);
    shell(StatusCode::OK, (&title, &inner), (&form_to, "'none'"))
}

const SEND: &str = "document.forms[0].submit()";

/// Goes back to the Space with the proof in the body of a form, so that nothing about the person
/// is in an address, where the browser's history and the logs of proxies would have it.
pub fn back(space: &Space, visit: &Visit, proof: &str) -> Response {
    let inner = format!(
        "<h1>Back to slim-m</h1>{shown}\
         <form class=\"actions\" method=\"post\" action=\"{to}\">\
         <input type=\"hidden\" name=\"service\" value=\"{service}\">\
         <input type=\"hidden\" name=\"state\" value=\"{state}\">\
         <input type=\"hidden\" name=\"proof\" value=\"{proof}\">\
         <button class=\"btn primary\" type=\"submit\">Continue</button></form>\
         <script>{SEND}</script>",
        shown = address(space),
        to = escape(&space.answer_at()),
        service = visit.service.name(),
        state = escape(&visit.state),
        proof = escape(proof),
    );
    let script = format!("'sha256-{}'", STANDARD.encode(Sha256::digest(SEND)));
    let policy = (&*space.origin, &*script);
    shell(StatusCode::OK, ("Back to slim-m", &inner), policy)
}

#[cfg(test)]
mod tests {
    use super::escape;

    #[test]
    fn nothing_from_outside_becomes_markup() {
        assert_eq!(escape("<a b='\"&"), "&lt;a b=&#39;&quot;&amp;");
    }
}
