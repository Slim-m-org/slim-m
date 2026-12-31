// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tests of what an audit row says about a change.

use super::*;
use serde_json::json;

fn install_route() -> &'static AuditedRoute {
    AUDITED_ROUTES
        .iter()
        .find(|r| r.action == "module.install")
        .unwrap()
}

fn detail_of(route: &AuditedRoute, body: &Value) -> Value {
    serde_json::from_str(&detail(route, Map::new(), Some(body))).unwrap()
}

#[test]
fn an_install_records_what_the_admin_approved_and_not_the_version_text() {
    let body = json!({
        "version": "0.2.0",
        "approved_host_capabilities": ["data.store", "message.post"],
        "approve_local_network": true,
        "reviewed_digest": "abc",
    });
    let detail = detail_of(install_route(), &body);
    assert_eq!(detail["approved"], json!(["data.store", "message.post"]));
    assert_eq!(detail["local_network"], json!(true));
    assert!(detail.get("version").is_none() && detail.get("reviewed_digest").is_none());
}

#[test]
fn an_install_that_approves_nothing_says_so_and_one_that_omits_it_says_nothing() {
    let none = detail_of(
        install_route(),
        &json!({"version": "1", "approved_host_capabilities": []}),
    );
    assert_eq!(none["approved"], json!([]));
    let omitted = detail_of(install_route(), &json!({"version": "1"}));
    assert!(omitted.get("approved").is_none());
}

#[test]
fn approvals_are_only_read_for_an_install_and_are_bounded() {
    let body = json!({"approved_host_capabilities": ["x".repeat(500)]});
    let other = AUDITED_ROUTES
        .iter()
        .find(|r| r.action == "module.enable")
        .unwrap();
    assert!(detail_of(other, &body).get("approved").is_none());
    let long = detail_of(install_route(), &body);
    assert_eq!(
        long["approved"][0].as_str().unwrap().chars().count(),
        MAX_NAME_CHARS
    );
}
