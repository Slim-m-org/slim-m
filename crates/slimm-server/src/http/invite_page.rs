// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /invite/{code}`: the page an https invite link opens.
//!
//! Chat apps linkify https and not `slimm://`, so the shareable form of an
//! invite is this page. It discloses exactly what `/invites/{code}/check`
//! does, and an unusable code answers one fixed page, so it cannot be used to
//! tell the four unusable states apart or to mine codes.

use axum::extract::{Path, State};
use axum::http::request::Parts;
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::Response;

use super::AppState;
use super::error::ApiError;
use super::extract::INVITE_CHECK;
use super::get_app::{System, Visitor, visitor};
use super::invites::invite_code_key;
use super::page_shell::{PageRateLimited, WEB_PROBE, escape, percent_encode, respond, shell};
use crate::store::InviteCheck;

pub(super) struct Landing {
    pub space: String,
    pub member_count: i64,
    pub invited_by: Option<String>,
    pub has_icon: bool,
    pub code: String,
    pub origin: Option<String>,
    pub visitor: Visitor,
}

pub(super) fn routes() -> axum::Router<AppState> {
    axum::Router::new().route("/invite/{code}", axum::routing::get(page))
}

async fn page(
    _limited: PageRateLimited<INVITE_CHECK>,
    Path(code): Path<String>,
    parts: Parts,
    State(state): State<AppState>,
) -> Result<Response, ApiError> {
    let key = invite_code_key(&code);
    let body = match state.store.check_invite(&key).await? {
        InviteCheck::Unusable => return Ok(respond(StatusCode::NOT_FOUND, unusable_page())),
        InviteCheck::Usable(meta) => Landing {
            space: state.store.deployment_name().await?,
            member_count: state.store.member_count().await?,
            invited_by: meta.invited_by,
            has_icon: state.store.space_landing().await?.icon_updated_at.is_some(),
            code: key,
            origin: request_origin(&parts),
            visitor: visitor(user_agent(&parts)),
        },
    };
    let mut response = respond(StatusCode::OK, landing_page(&body));
    response
        .headers_mut()
        .insert(header::VARY, HeaderValue::from_static("User-Agent"));
    Ok(response)
}

pub(super) fn user_agent(parts: &Parts) -> &str {
    parts
        .headers
        .get(header::USER_AGENT)
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default()
}

/// The scheme and host the visitor used, or None when the Host header is not
/// a plain host[:port]. Only ever echoed back to the same visitor.
pub(super) fn request_origin(parts: &Parts) -> Option<String> {
    let host = parts.headers.get(header::HOST)?.to_str().ok()?;
    let plain = !host.is_empty()
        && host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b':' | b'[' | b']'));
    if !plain {
        return None;
    }
    let scheme = match parts
        .headers
        .get("x-forwarded-proto")
        .and_then(|v| v.to_str().ok())
    {
        Some("https") => "https",
        _ => "http",
    };
    Some(format!("{scheme}://{host}"))
}

pub(super) fn unusable_page() -> String {
    shell(
        "Invite not available - slim-m",
        "<h1>This invite is not available</h1>\
         <p class=\"muted\">It may have expired or already been used. \
         Ask the person who sent it for a new one.</p>",
        "",
    )
}

/// The browser first, since it always works; the app opens nothing where it is not installed.
pub(super) fn landing_page(landing: &Landing) -> String {
    let code = percent_encode(&landing.code);
    let icon = if landing.has_icon {
        format!(
            "<img class=\"icon\" alt=\"\" src=\"/invites/{code}/icon\" width=\"72\" height=\"72\">"
        )
    } else {
        String::new()
    };
    let invited_by = landing
        .invited_by
        .as_deref()
        .map(|name| format!("{} invited you to join", escape(name)))
        .unwrap_or_else(|| "You are invited to join".to_owned());
    let members = match landing.member_count {
        1 => "1 member".to_owned(),
        n => format!("{n} members"),
    };
    let (open_app, browser, script) = match &landing.origin {
        Some(origin) => {
            let server = percent_encode(origin);
            (
                format!(
                    "<a class=\"btn\" id=\"app\" href=\"slimm://join?server={server}&amp;code={code}\">\
                     Open in slim-m</a>"
                ),
                format!(
                    "<a class=\"btn primary\" id=\"web\" hidden href=\"/app/#/join?server={server}&amp;code={code}\">\
                     Open in browser</a>"
                ),
                WEB_PROBE,
            )
        }
        None => (String::new(), String::new(), ""),
    };
    let download = download_section(landing.visitor);
    let inner = format!(
        "{icon}<p class=\"muted\">{invited_by}</p><h1>{space}</h1>\
         <p class=\"muted\">{members}</p>\
         <div class=\"actions\">{browser}{open_app}</div>{download}\
         <p class=\"muted foot\">Invite code <strong>{plain}</strong></p>",
        space = escape(&landing.space),
        plain = escape(&landing.code),
    );
    shell(&format!("Join {} - slim-m", landing.space), &inner, script)
}

/// The store finds the visitor's own country from an address that names none.
const APP_STORE_URL: &str = "https://apps.apple.com/app/id6794496135";

/// Where the app comes from, as a quiet line under the buttons.
pub(super) fn download_section(visitor: Visitor) -> String {
    let store = app_store_link("Get it on the App Store");
    match visitor {
        Visitor::Desktop(system) => {
            no_app_yet(&download_link(system), "") + &other_systems(system, "")
        }
        Visitor::Ios => no_app_yet(&store, ""),
        Visitor::MacOrIpad => {
            no_app_yet(&download_link(System::Mac), " on-mouse")
                + &other_systems(System::Mac, " on-mouse")
                + &no_app_yet(&store, " on-touch")
        }
        Visitor::Unknown => no_app_yet(
            &(System::ALL.map(download_link).join(" ")
                + " "
                + &app_store_link("Download for iPhone")),
            "",
        ),
    }
}

fn no_app_yet(links: &str, class: &str) -> String {
    format!("<p class=\"muted note get{class}\">No app yet? {links}</p>")
}

fn download_link(system: System) -> String {
    format!(
        "<a href=\"/get/{}\">Download for {}</a>",
        system.slug(),
        system.name()
    )
}

fn app_store_link(label: &str) -> String {
    format!("<a href=\"{APP_STORE_URL}\">{label}</a>")
}

/// Every system but `own` by name, the iPhone last.
fn other_systems(own: System, class: &str) -> String {
    let mut links: Vec<String> = System::ALL
        .into_iter()
        .filter(|system| *system != own)
        .map(|system| format!("<a href=\"/get/{}\">{}</a>", system.slug(), system.name()))
        .collect();
    links.push(format!("<a href=\"{APP_STORE_URL}\">iPhone</a>"));
    format!(
        "<p class=\"muted note{class}\">Other systems: {}</p>",
        links.join(" ")
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn landing(space: &str) -> Landing {
        Landing {
            space: space.to_owned(),
            member_count: 3,
            invited_by: Some("Ada".to_owned()),
            has_icon: true,
            code: "abc234".to_owned(),
            origin: Some("https://chat.example".to_owned()),
            visitor: Visitor::Desktop(System::Windows),
        }
    }

    #[test]
    fn space_name_is_escaped() {
        let html = landing_page(&landing("<script>alert(1)</script>"));
        assert!(!html.contains("<script>alert(1)"));
        assert!(html.contains("&lt;script&gt;alert(1)"));
    }

    #[test]
    fn deep_link_carries_server_and_code() {
        let html = landing_page(&landing("Home"));
        assert!(html.contains("slimm://join?server=https%3A%2F%2Fchat.example&amp;code=abc234"));
        assert!(
            html.contains("href=\"/app/#/join?server=https%3A%2F%2Fchat.example&amp;code=abc234\"")
        );
        assert!(html.contains("/invites/abc234/icon"));
    }

    #[test]
    fn no_origin_drops_app_links_but_keeps_download() {
        let mut model = landing("Home");
        model.origin = None;
        let html = landing_page(&model);
        assert!(!html.contains("slimm://"));
        assert!(!html.contains("fetch("));
        assert!(html.contains("href=\"/get/windows\">Download for Windows</a>"));
    }

    #[test]
    fn the_browser_comes_before_the_app_and_the_app_leads_where_there_is_no_web_client() {
        let html = page_for(Visitor::Ios);
        let browser = html.find("Open in browser</a>").expect("the browser");
        let app = html.find("Open in slim-m</a>").expect("the app");
        assert!(browser < app);
        assert!(html.contains("class=\"btn primary\" id=\"web\" hidden"));
        assert!(html.contains("#web[hidden]+#app{"));
        assert_eq!(html.matches("btn primary").count(), 1);
    }

    fn page_for(visitor: Visitor) -> String {
        let mut model = landing("Home");
        model.visitor = visitor;
        landing_page(&model)
    }

    #[test]
    fn each_system_gets_its_own_button_and_the_others_by_name() {
        for own in System::ALL {
            let html = page_for(Visitor::Desktop(own));
            assert!(html.contains(&format!("Download for {}</a>", own.name())));
            assert_eq!(html.matches("Download for ").count(), 1);
            for system in System::ALL {
                assert!(html.contains(&format!("href=\"/get/{}\"", system.slug())));
            }
            assert!(html.contains("Other systems:"));
            assert!(html.contains(&format!("href=\"{APP_STORE_URL}\">iPhone</a>")));
            assert!(!html.contains("Run anyway"));
        }
    }

    #[test]
    fn an_iphone_is_sent_to_the_app_store() {
        let html = page_for(Visitor::Ios);
        assert!(!html.contains("/get/"));
        assert!(!html.contains("TestFlight"));
        assert!(html.contains(&format!(
            "href=\"{APP_STORE_URL}\">Get it on the App Store</a>"
        )));
        assert!(html.contains("Open in browser</a>"));
    }

    #[test]
    fn a_mac_page_carries_the_ipad_answer_for_a_touch_screen() {
        let html = page_for(Visitor::MacOrIpad);
        assert!(html.contains("on-mouse\">No app yet? <a href=\"/get/macos\">"));
        assert!(html.contains(&format!(
            "on-touch\">No app yet? <a href=\"{APP_STORE_URL}\">"
        )));
    }

    #[test]
    fn an_unknown_system_is_offered_all_by_name() {
        let html = page_for(Visitor::Unknown);
        for system in System::ALL {
            assert!(html.contains(&format!("Download for {}</a>", system.name())));
        }
        assert!(html.contains("Download for iPhone</a>"));
    }
}
