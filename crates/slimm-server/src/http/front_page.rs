// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /`: what a person sees who opens a Space's bare address.
//!
//! It names the Space and says whether an invite is needed, no more than
//! `/version` tells anybody. The picture shows only where anybody may join; a
//! letter stands in for it elsewhere. `/?icon` answers the picture, so that no
//! other address is taken.

use axum::extract::{Query, State};
use axum::http::request::Parts;
use axum::http::{HeaderValue, StatusCode, header};
use axum::response::Response;
use axum::routing::get;

use super::AppState;
use super::claim_token::ClaimToken;
use super::error::ApiError;
use super::extract::READ;
use super::get_app::{Visitor, visitor};
use super::invite_page::{download_section, request_origin, user_agent};
use super::page_shell::{PageRateLimited, WEB_PROBE, escape, percent_encode, respond, shell};
use crate::store::JoinPolicy;

/// Who the Space is for right now.
#[derive(Clone, Copy)]
enum Door {
    /// Nobody owns it yet.
    Unclaimed,
    /// Nobody owns it, and only the owner's setup link (`SLIMM_CLAIM_TOKEN`) can.
    AwaitsOwnerLink,
    Invite,
    Open,
}

struct Front {
    space: String,
    door: Door,
    shows_icon: bool,
    origin: Option<String>,
    visitor: Visitor,
}

#[derive(serde::Deserialize)]
struct Asked {
    icon: Option<String>,
}

/// Only reading methods; any other one on `/` stays the plain 404 it was.
pub(super) fn routes() -> axum::Router<AppState> {
    axum::Router::new().route("/", get(page).fallback(super::request_trace::unmatched))
}

async fn page(
    _limited: PageRateLimited<READ>,
    Query(asked): Query<Asked>,
    parts: Parts,
    State(state): State<AppState>,
    claim: Option<axum::Extension<ClaimToken>>,
) -> Result<Response, ApiError> {
    let door = door(&state, claim.is_some()).await?;
    let shows_icon =
        matches!(door, Door::Open) && state.store.space_landing().await?.icon_updated_at.is_some();
    if asked.icon.is_some() {
        return if shows_icon {
            super::space_picture_image(&state, super::SpacePicture::Icon).await
        } else {
            Err(ApiError::NotFound("no icon"))
        };
    }
    let front = Front {
        space: state.store.deployment_name().await?,
        door,
        shows_icon,
        origin: request_origin(&parts),
        visitor: visitor(user_agent(&parts)),
    };
    let mut response = respond(StatusCode::OK, front_page(&front));
    response
        .headers_mut()
        .insert(header::VARY, HeaderValue::from_static("User-Agent"));
    Ok(response)
}

async fn door(state: &AppState, owner_link: bool) -> Result<Door, ApiError> {
    Ok(if !state.store.is_bootstrapped().await? {
        if owner_link {
            Door::AwaitsOwnerLink
        } else {
            Door::Unclaimed
        }
    } else {
        match state.store.join_policy().await? {
            JoinPolicy::Invite => Door::Invite,
            JoinPolicy::Open => Door::Open,
        }
    })
}

/// The first letter of the name on a coloured tile, where there is no picture to show.
fn letter_tile(space: &str) -> String {
    let letter = space
        .chars()
        .find(|c| c.is_alphanumeric())
        .map_or_else(|| "#".to_owned(), |c| c.to_uppercase().collect());
    format!("<div class=\"icon letter\" aria-hidden=\"true\">{letter}</div>")
}

fn front_page(front: &Front) -> String {
    let icon = if front.shows_icon {
        "<img class=\"icon\" alt=\"\" src=\"/?icon\" width=\"72\" height=\"72\">".to_owned()
    } else {
        letter_tile(&front.space)
    };
    let line = match front.door {
        Door::Unclaimed => Some("This Space is not set up yet."),
        Door::AwaitsOwnerLink => {
            Some("This Space is not set up yet. Its owner opens it with their setup link.")
        }
        Door::Invite => Some("You need an invite to join."),
        Door::Open => None,
    };
    let line = line.map_or(String::new(), |line| {
        format!("<p class=\"muted\">{line}</p>")
    });
    let (below, script) = match front.door {
        Door::AwaitsOwnerLink => (String::new(), ""),
        _ => (ways_in(front), WEB_PROBE),
    };
    let inner = format!("{icon}<h1>{}</h1>{line}{below}", escape(&front.space));
    shell(&format!("{} - slim-m", front.space), &inner, script)
}

/// The browser first where it is served, then the app and where to get it.
fn ways_in(front: &Front) -> String {
    let (open_app, address) = match &front.origin {
        Some(origin) => (
            format!(
                "<a class=\"btn\" id=\"app\" href=\"slimm://join?server={}\">Open in slim-m</a>",
                percent_encode(origin)
            ),
            format!(
                "<p class=\"muted foot\">Address in the app <strong>{}</strong></p>",
                escape(origin)
            ),
        ),
        None => (String::new(), String::new()),
    };
    format!(
        "<div class=\"actions\">\
         <a class=\"btn primary\" id=\"web\" hidden href=\"/app/\">Open in browser</a>{open_app}</div>\
         {}{address}",
        download_section(front.visitor)
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::get_app::System;

    fn front(door: Door) -> Front {
        Front {
            space: "<b>Home</b>".to_owned(),
            door,
            shows_icon: true,
            origin: Some("https://chat.example".to_owned()),
            visitor: Visitor::Desktop(System::Windows),
        }
    }

    #[test]
    fn the_space_name_is_escaped_everywhere() {
        let html = front_page(&front(Door::Open));
        assert!(!html.contains("<b>Home"));
        assert!(html.contains("<h1>&lt;b&gt;Home&lt;/b&gt;</h1>"));
        assert!(html.contains("<title>&lt;b&gt;Home&lt;/b&gt; - slim-m</title>"));
    }

    #[test]
    fn the_browser_comes_first_and_the_invite_line_only_when_needed() {
        let html = front_page(&front(Door::Invite));
        let browser = html.find("Open in browser</a>").expect("the browser");
        let app = html.find("Open in slim-m</a>").expect("the app");
        assert!(browser < app);
        assert!(html.contains("href=\"/app/\""));
        assert!(html.contains("slimm://join?server=https%3A%2F%2Fchat.example\""));
        assert!(html.contains("You need an invite to join."));
        assert!(html.contains("No app yet? "));
        assert!(!front_page(&front(Door::Open)).contains("invite"));
    }

    #[test]
    fn a_letter_stands_in_for_a_picture_that_is_not_shown() {
        let mut front = front(Door::Invite);
        front.shows_icon = false;
        assert!(front_page(&front).contains(">B</div>"));
        for (name, letter) in [("\u{e9}cole", "\u{c9}"), ("  'Home'", "H"), ("<&>", "#")] {
            assert!(letter_tile(name).contains(&format!(">{letter}</div>")));
        }
    }

    #[test]
    fn a_space_waiting_for_its_owner_link_offers_no_way_past_it() {
        let html = front_page(&front(Door::AwaitsOwnerLink));
        assert!(html.contains("setup link"));
        assert!(!html.contains("href=\"/app/"));
        assert!(!html.contains("slimm://"));
        assert!(!html.contains("fetch("));
    }
}
