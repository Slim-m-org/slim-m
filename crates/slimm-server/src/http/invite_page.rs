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
use super::open_buttons::{Help, open_buttons, open_script};
use super::page_shell::{PageRateLimited, escape, percent_encode, respond, shell};
use super::system_logos::{APP_STORE_URL, logo_row};
use crate::store::InviteCheck;

pub(super) struct Landing {
    pub space: String,
    pub member_count: i64,
    pub invited_by: Option<String>,
    pub has_icon: bool,
    /// When the banner was set, which also keeps an old one out of the browser's cache.
    pub banner_updated_at: Option<i64>,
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
        InviteCheck::Usable(meta) => {
            let pictures = state.store.space_landing().await?;
            Landing {
                space: state.store.deployment_name().await?,
                member_count: state.store.member_count().await?,
                invited_by: meta.invited_by,
                has_icon: pictures.icon_updated_at.is_some(),
                banner_updated_at: pictures.banner_updated_at,
                code: key,
                origin: request_origin(&parts),
                visitor: visitor(user_agent(&parts)),
            }
        }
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
/// a plain host[:port]. Only ever echoed back to the same visitor. Behind two
/// proxies the first entry is the one the visitor reached.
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
        .and_then(|list| list.split(',').next())
        .map(str::trim)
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

pub(super) fn landing_page(landing: &Landing) -> String {
    let code = percent_encode(&landing.code);
    let banner = landing.banner_updated_at.map_or(String::new(), |set| {
        format!("<img class=\"banner\" alt=\"\" src=\"/invites/{code}/banner?v={set}\">")
    });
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
    let (open, script) = match &landing.origin {
        Some(origin) => {
            let join = format!("join?server={}&amp;code={code}", percent_encode(origin));
            let app = format!("slimm://{join}");
            let web = format!("/app/#/{join}");
            (
                open_buttons(Some(&app), &web, Help::GetApp(landing.visitor)),
                open_script(),
            )
        }
        None => (String::new(), String::new()),
    };
    let download = download_section(landing.visitor);
    let inner = format!(
        "{banner}{icon}<p class=\"muted\">{invited_by}</p><h1>{space}</h1>\
         <p class=\"muted\">{members}</p>\
         {open}{download}\
         <p class=\"muted foot\">Invite code <strong>{plain}</strong></p>",
        space = escape(&landing.space),
        plain = escape(&landing.code),
    );
    shell(&format!("Join {} - slim-m", landing.space), &inner, &script)
}

/// Where the app comes from, as a quiet row under the buttons.
pub(super) fn download_section(visitor: Visitor) -> String {
    match visitor {
        Visitor::Desktop(system) => logo_row(Some(system), ""),
        Visitor::Ios => app_store(""),
        Visitor::MacOrIpad => logo_row(Some(System::Mac), " on-mouse") + &app_store(" on-touch"),
        Visitor::Unknown => logo_row(None, ""),
    }
}

/// In words: the one way for somebody on a phone, where nothing hovers.
fn app_store(class: &str) -> String {
    format!(
        "<p class=\"muted note get{class}\">No app yet? \
         <a href=\"{APP_STORE_URL}\">Get it on the App Store</a></p>"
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
            banner_updated_at: None,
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
    fn the_banner_leads_the_card_only_where_one_is_set() {
        assert!(!landing_page(&landing("Home")).contains("<img class=\"banner\""));
        let mut model = landing("Home");
        model.banner_updated_at = Some(7);
        let html = landing_page(&model);
        assert!(
            html.contains(
                "<main><img class=\"banner\" alt=\"\" src=\"/invites/abc234/banner?v=7\">"
            )
        );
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
    fn the_address_is_the_one_the_visitor_used_behind_any_number_of_proxies() {
        let origin = |proto: Option<&str>| {
            let mut request = axum::http::Request::builder().header("host", "chat.example");
            if let Some(proto) = proto {
                request = request.header("x-forwarded-proto", proto);
            }
            request_origin(&request.body(()).expect("a request").into_parts().0)
                .expect("an address")
        };
        for proto in ["https", "https, http", "https,http", " https , http"] {
            assert_eq!(origin(Some(proto)), "https://chat.example", "{proto:?}");
        }
        for proto in [None, Some("http"), Some("http, https"), Some("")] {
            assert_eq!(origin(proto), "http://chat.example", "{proto:?}");
        }
    }

    #[test]
    fn no_origin_drops_app_links_but_keeps_download() {
        let mut model = landing("Home");
        model.origin = None;
        let html = landing_page(&model);
        assert!(!html.contains("slimm://"));
        assert!(!html.contains("fetch("));
        assert!(html.contains("href=\"/get/windows\" class=\"own\""));
    }

    #[test]
    fn the_app_comes_first_and_the_web_stands_beside_it() {
        let html = page_for(Visitor::Ios);
        let app = html.find(">Open in app</a>").expect("the app");
        let web = html.find(">Open in web</a>").expect("the web");
        assert!(app < web);
        assert_eq!(html.matches("btn primary").count(), 1);
        assert!(html.contains("<a class=\"btn primary\" id=\"app\" href=\"slimm://join?"));
        assert!(html.contains(&open_script()));
    }

    fn page_for(visitor: Visitor) -> String {
        let mut model = landing("Home");
        model.visitor = visitor;
        landing_page(&model)
    }

    /// What is left to read once every tag is gone.
    fn words(html: &str) -> String {
        let body = html.split("<main>").nth(1).expect("a page");
        body.split('<')
            .filter_map(|part| part.split_once('>'))
            .map(|(_, text)| text)
            .collect::<Vec<_>>()
            .join(" ")
    }

    #[test]
    fn the_systems_are_logos_and_their_names_only_come_up_on_hover() {
        for own in System::ALL {
            let html = page_for(Visitor::Desktop(own));
            for system in System::ALL {
                assert!(html.contains(&format!("href=\"/get/{}\"", system.slug())));
                let name = format!("aria-label=\"Download for {}\"", system.name());
                assert_eq!(html.matches(&name).count(), 1);
                assert!(!words(&html).contains(system.name()));
            }
            assert!(html.contains("aria-label=\"Download for iPhone\""));
            assert!(!words(&html).contains("iPhone"));
            assert!(!words(&html).contains("Other systems"));
            let (_, row) = html
                .split_once("aria-label=\"Get the app\">")
                .expect("a row");
            assert!(row.starts_with(&format!("<a href=\"/get/{}\" class=\"own\"", own.slug())));
            assert_eq!(html.matches("class=\"own\"").count(), 1);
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
    }

    #[test]
    fn a_mac_page_carries_the_ipad_answer_for_a_touch_screen() {
        let html = page_for(Visitor::MacOrIpad);
        assert!(html.contains("on-mouse\" aria-label=\"Get the app\"><a href=\"/get/macos\""));
        assert!(html.contains(&format!(
            "on-touch\">No app yet? <a href=\"{APP_STORE_URL}\">"
        )));
    }

    #[test]
    fn an_unknown_system_is_offered_all_and_none_stands_out() {
        let html = page_for(Visitor::Unknown);
        for system in System::ALL {
            assert!(html.contains(&format!("Download for {}\"", system.name())));
        }
        assert!(html.contains("Download for iPhone\""));
        assert!(!html.contains("class=\"own\""));
    }
}
