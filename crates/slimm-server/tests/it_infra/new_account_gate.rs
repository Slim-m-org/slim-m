// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every route that writes has to say whether a new account may use it.
//!
//! A route that shows words or files to others, or reaches another person, goes in
//! `ASKS` and must ask `http::new_account`. Anything else goes in `FREE`. A route in
//! neither fails here, so a new one cannot be forgotten.

use std::collections::BTreeSet;
use std::path::Path;

use crate::openapi_429_coverage::resolve_handler;
use crate::support;
use support::openapi::{Method, extract_router_routes};

mod routes;

use routes::{ASKS, FREE};

#[test]
fn every_writing_route_is_classified() {
    let manifest = Path::new(env!("CARGO_MANIFEST_DIR"));
    let served: BTreeSet<(String, String)> = extract_router_routes(manifest)
        .iter()
        .filter(|r| !matches!(r.method, Method::Get | Method::Head | Method::Delete))
        .map(|r| (r.method.as_str().to_owned(), r.path.clone()))
        .collect();
    let asks = ASKS.iter().map(|(m, p, _)| (*m, *p));
    let listed: BTreeSet<(String, String)> = asks
        .chain(FREE.iter().copied())
        .map(|(m, p)| (m.to_owned(), p.to_owned()))
        .collect();
    let unlisted: Vec<_> = served.difference(&listed).collect();
    assert!(
        unlisted.is_empty(),
        "say whether a new account may use these, in new_account_gate/routes.rs: {unlisted:#?}"
    );
    let stale: Vec<_> = listed.difference(&served).collect();
    assert!(stale.is_empty(), "no such route any more: {stale:#?}");
    assert_eq!(
        listed.len(),
        ASKS.len() + FREE.len(),
        "a route is listed twice"
    );
}

#[test]
fn every_listed_route_asks() {
    let manifest = Path::new(env!("CARGO_MANIFEST_DIR"));
    let served = extract_router_routes(manifest);
    for (method, path, through) in ASKS {
        let route = served
            .iter()
            .find(|r| r.method.as_str() == *method && r.path == *path)
            .unwrap_or_else(|| panic!("{method} {path} is not served"));
        let (file, handler) = resolve_handler(manifest, route)
            .unwrap_or_else(|| panic!("{method} {path}: handler not found"));
        assert!(
            handler.body.contains(through),
            "{method} {path} ({file}) no longer calls {through}"
        );
    }
}

/// The helpers a route may ask through have to ask themselves.
#[test]
fn every_helper_asks() {
    let manifest = Path::new(env!("CARGO_MANIFEST_DIR"));
    for (file, helper) in [
        ("src/http/attachment_uploads.rs", "fn may_attach("),
        ("src/http/members/member_nicknames.rs", "fn apply_set("),
        ("src/http/new_account.rs", "fn ask_to_send("),
        (
            "src/http/messages/message_send/prepare.rs",
            "async fn ready(",
        ),
        ("src/http/auth/trial.rs", "fn signup("),
        ("src/http/gifs.rs", "async fn require_attach_files("),
    ] {
        let source = std::fs::read_to_string(manifest.join(file)).expect("source file");
        let body = support::function_body(&source, helper);
        assert!(
            body.contains("new_account::")
                || body.contains("ask(state")
                || body.contains("may_attach("),
            "{helper} in {file} no longer asks"
        );
    }
}
