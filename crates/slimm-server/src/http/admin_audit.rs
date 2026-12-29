// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The admin audit log: every successful admin write is recorded by one
//! middleware, keyed on the matched route, and `/space/audit-log` reads it.
//!
//! One table of audited routes instead of a call in each handler, so a new
//! admin route is one line here, and `tests/it_spaces/admin_audit.rs` fails when a
//! mutating route is neither audited nor listed as exempt.

use std::collections::BTreeMap;

use axum::Router;
use axum::body::{Body, HttpBody, to_bytes};
use axum::extract::{FromRequestParts, MatchedPath, Query, RawPathParams, Request, State};
use axum::http::request::Parts;
use axum::http::{Method, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use serde::Serialize;
use serde_json::{Map, Value};

use super::AppState;
use super::error::ApiError;
use super::extract::{Authed, Json, enforce, require_manage_server};
use super::finish_writes::HandlerEnds;
use crate::ids::{RoleId, UserId};
use crate::ratelimit::Class;
use crate::store::AdminAuditEntry;

mod audited_routes;
mod body_tap;
mod filters;
mod groups;
mod permission_changes;
mod redaction;
mod replay;
mod search;
mod thread_edits;

use body_tap::{BodyTap, Seen};
pub(crate) use thread_edits::thread_was_edited;

pub use audited_routes::{AUDITED_ROUTES, AuditedRoute};
pub use groups::{GROUPS, UNROUTED_ACTIONS};
pub(crate) use permission_changes::PermissionChanges;

/// The role a write gave, when neither its path nor its body names it.
#[derive(Clone, Copy)]
pub(crate) struct RoleGiven(pub RoleId);

/// Request and response bodies past this are not read for field names or ids.
const MAX_INSPECTED_BODY: usize = 64 * 1024;
const MAX_FIELDS: usize = 32;
const MAX_NAME_CHARS: usize = 100;
/// Well under the 4096 characters the table's CHECK allows, so a row is never refused for its detail.
const MAX_DETAIL_CHARS: usize = 3500;
const RECORD_ATTEMPTS: u32 = 3;
const PAGE_DEFAULT: i64 = 50;
const PAGE_MAX: i64 = 200;

pub fn routes() -> Router<AppState> {
    Router::new().route("/space/audit-log", get(list))
}

fn audited(method: &Method, path: &str) -> Option<&'static AuditedRoute> {
    AUDITED_ROUTES
        .iter()
        .find(|route| route.method == method && route.path == path)
}

pub(super) fn is_audited(method: &Method, path: &str) -> bool {
    audited(method, path).is_some()
}

/// Marks the answer for a handler that was cut off, which may have made its change.
#[derive(Clone, Copy)]
struct CutOff;

/// The handler's answer, or a timeout once it has taken as long as it may.
async fn answer_in_time(route: &AuditedRoute, request: Request, next: Next) -> Response {
    let Some(&HandlerEnds(at)) = request.extensions().get() else {
        return next.run(request).await;
    };
    let answer = tokio::time::timeout_at(at, next.run(request)).await;
    answer.unwrap_or_else(|_| {
        tracing::error!(
            action = route.action,
            "an admin change took too long and was cut off"
        );
        let mut response = StatusCode::GATEWAY_TIMEOUT.into_response();
        response.extensions_mut().insert(CutOff);
        response
    })
}

/// Records the change after the handler succeeds. A failed write to the log
/// is logged and never turns a completed change into an error.
pub async fn record(State(state): State<AppState>, request: Request, next: Next) -> Response {
    let Some(route) = request
        .extensions()
        .get::<MatchedPath>()
        .and_then(|matched| audited(request.method(), matched.as_str()))
    else {
        return next.run(request).await;
    };
    let (mut parts, body) = request.into_parts();
    let actor = Authed::from_request_parts(&mut parts, &state).await.ok();
    let params = path_params(&mut parts, &state).await;
    let (body, tap, declared_large) = inspect_json(&parts.headers, body);
    let request = Request::from_parts(parts, body);
    // `finish_writes` is around this, so a dropped request cannot commit a change unlogged.
    let response = answer_in_time(route, request, next).await;
    let seen = tap.map(BodyTap::finish);
    log_change(
        &state,
        route,
        actor,
        (params, declared_large, seen),
        response,
    )
    .await
}

/// Writes the row for a handler that has answered; the response is passed on unchanged.
async fn log_change(
    state: &AppState,
    route: &'static AuditedRoute,
    actor: Option<Authed>,
    (params, declared_large, seen): (Map<String, Value>, bool, Option<Seen>),
    response: Response,
) -> Response {
    let Some(Authed(ctx)) = actor else {
        return response;
    };
    let was_cut_off = response.extensions().get::<CutOff>().is_some();
    if !response.status().is_success() && !was_cut_off {
        return response;
    }
    let (request_json, uninspected) = match seen {
        Some(Seen::Json(json)) => (Some(json), false),
        Some(Seen::Unread) => (None, true),
        Some(Seen::NotJson) | None => (None, declared_large),
    };
    let (response, target) = match route.target {
        Some(name) => (
            response,
            params.get(name).and_then(Value::as_str).map(str::to_owned),
        ),
        None => created_id(response).await,
    };
    let params_key = Value::Object(params.clone()).to_string();
    let mut detail = detail(route, params, request_json.as_ref());
    if let Some(RoleGiven(role)) = response.extensions().get::<RoleGiven>() {
        let given = serde_json::json!({ "role_id": role.to_string() });
        detail = marked(&detail, "params", given);
    }
    if uninspected {
        detail = marked(&detail, "uninspected", Value::Bool(true));
    }
    if was_cut_off {
        detail = marked(&detail, "cut_off", Value::from("outcome unknown"));
    }
    let changed = response.extensions().get::<PermissionChanges>();
    let written = changed.map_or_else(|| detail.clone(), |c| with_changes(&detail, c));
    let body = request_json
        .as_ref()
        .map(Value::to_string)
        .unwrap_or_default();
    let attempt = Attempt {
        actor: ctx.user_id,
        target: target.as_deref(),
        params: &params_key,
        identity: &detail,
        detail: &written,
        body: (!uninspected).then_some(body.as_str()),
    };
    write_row(state, route, &attempt).await;
    response
}

/// Whether a repeat of this write inside the replay window is the same change, as for an idempotent PUT or DELETE.
fn is_replayable(method: &Method) -> bool {
    method == Method::PUT || method == Method::DELETE
}

struct Attempt<'a> {
    actor: UserId,
    target: Option<&'a str>,
    params: &'a str,
    /// The detail a replay is judged by, which leaves out what the write found changed.
    identity: &'a str,
    detail: &'a str,
    /// The request values, when they were read; a write whose values are unknown is never a replay.
    body: Option<&'a str>,
}

/// Retries a failed insert, then falls back to an empty detail so the action and actor are always kept.
async fn write_row(state: &AppState, route: &AuditedRoute, attempt: &Attempt<'_>) {
    let actor = attempt.actor.to_string();
    let identity = replay::Write {
        actor: &actor,
        path: route.path,
        action: route.action,
        target: attempt.target,
        params: attempt.params,
        detail: attempt.identity,
        body: attempt.body.unwrap_or_default(),
    };
    // Every write takes the slot, so a POST between two DELETEs of one target ends the first's replay.
    let repeats_latest = identity.is_replay();
    forget_installed_module(&identity);
    if is_replayable(&route.method) && attempt.body.is_some() && repeats_latest {
        return;
    }
    let mut last_error = None;
    for tries in 0..RECORD_ATTEMPTS {
        let detail = if tries + 1 == RECORD_ATTEMPTS {
            "{}"
        } else {
            attempt.detail
        };
        match state
            .store
            .record_admin_change(attempt.actor, route.action, attempt.target, detail)
            .await
        {
            Ok(()) => return,
            Err(error) => last_error = Some(error),
        }
    }
    identity.forget();
    if let Some(error) = last_error {
        tracing::error!(%error, action = route.action, "could not record an admin change");
    }
}

/// A package install puts a module back on another path, so the uninstall remembered for it is stale.
fn forget_installed_module(install: &replay::Write<'_>) {
    let (true, Some(id)) = (install.action == "module.install_file", install.target) else {
        return;
    };
    replay::Write {
        path: "/space/dock/modules/{id}/install",
        action: "module.uninstall",
        params: &serde_json::json!({ "id": id }).to_string(),
        detail: "",
        body: "",
        ..*install
    }
    .forget();
}

fn marked(detail: &str, name: &str, value: Value) -> String {
    let mut object = match serde_json::from_str(detail) {
        Ok(Value::Object(object)) => object,
        _ => Map::new(),
    };
    object.insert(name.into(), value);
    Value::Object(object).to_string()
}

/// Adds what a permission write changed, unless that would push the row past its size limit.
fn with_changes(detail: &str, changed: &PermissionChanges) -> String {
    let Ok(Value::Object(mut object)) = serde_json::from_str(detail) else {
        return detail.to_owned();
    };
    let mut kept = changed.changes.clone();
    loop {
        if kept.is_empty() {
            return detail.to_owned();
        }
        object.insert("overwrites".into(), serde_json::json!(kept));
        let omitted = changed.omitted + changed.changes.len() - kept.len();
        if omitted > 0 {
            object.insert("overwrites_omitted".into(), Value::from(omitted));
        }
        let text = Value::Object(object.clone()).to_string();
        if text.chars().count() <= MAX_DETAIL_CHARS {
            return text;
        }
        kept.pop();
    }
}

async fn path_params(parts: &mut Parts, state: &AppState) -> Map<String, Value> {
    let Ok(raw) = RawPathParams::from_request_parts(parts, state).await else {
        return Map::new();
    };
    raw.iter()
        .map(|(key, value)| (key.to_owned(), Value::from(value)))
        .collect()
}

fn is_json(headers: &axum::http::HeaderMap) -> bool {
    headers
        .get(header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.starts_with("application/json"))
}

/// Wraps a JSON body so the log can read it after the handler has, without holding the request
/// back: nothing is awaited here, so a slow body costs the handler's own timing and no more.
fn inspect_json(headers: &axum::http::HeaderMap, body: Body) -> (Body, Option<BodyTap>, bool) {
    if !is_json(headers) {
        return (body, None, false);
    }
    let declared = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.parse::<usize>().ok());
    if declared.is_some_and(|length| length > MAX_INSPECTED_BODY) {
        return (body, None, true);
    }
    let (body, tap) = body_tap::tap(body, MAX_INSPECTED_BODY);
    (body, Some(tap), false)
}

/// Whether the body is known to fit the inspection cap; one that may not is passed through whole.
fn fits_inspection(body: &Body) -> bool {
    HttpBody::size_hint(body)
        .upper()
        .is_some_and(|upper| upper <= MAX_INSPECTED_BODY as u64)
}

async fn created_id(response: Response) -> (Response, Option<String>) {
    if !is_json(response.headers()) || !fits_inspection(response.body()) {
        return (response, None);
    }
    let (parts, body) = response.into_parts();
    let Ok(bytes) = to_bytes(body, MAX_INSPECTED_BODY).await else {
        return (Response::from_parts(parts, Body::empty()), None);
    };
    let id = serde_json::from_slice::<Value>(&bytes)
        .ok()
        .and_then(|json| match json.get("id").or_else(|| json.get("code")) {
            Some(Value::String(id)) => Some(id.clone()),
            Some(Value::Number(id)) => Some(id.to_string()),
            _ => None,
        });
    (Response::from_parts(parts, Body::from(bytes)), id)
}

fn detail(route: &AuditedRoute, mut params: Map<String, Value>, body: Option<&Value>) -> String {
    let mut detail = Map::new();
    if let Some(target) = route.target {
        params.remove(target);
    }
    if !params.is_empty() {
        let params = params
            .into_iter()
            .map(|(key, value)| (clip(&key), clip_value(value)))
            .collect();
        detail.insert("params".into(), Value::Object(params));
    }
    if let Some(Value::Object(fields)) = body {
        let names: Vec<Value> = fields
            .keys()
            .take(MAX_FIELDS)
            .map(|name| Value::from(clip(name)))
            .collect();
        if !names.is_empty() {
            detail.insert("fields".into(), Value::Array(names));
        }
        if let Some(Value::String(name)) = fields.get("name") {
            detail.insert("name".into(), Value::from(clip(name)));
        }
        if route.action == "bot.prefix"
            && let Some(Value::String(prefix)) = fields.get("prefix")
        {
            detail.insert("prefix".into(), Value::from(clip(prefix.trim())));
        }
        if route.action == "module.install" || route.action == "module.install_file" {
            insert_approvals(&mut detail, fields);
        }
    }
    bounded(detail)
}

fn clip(text: &str) -> String {
    text.chars().take(MAX_NAME_CHARS).collect()
}

fn clip_value(value: Value) -> Value {
    match value {
        Value::String(text) => Value::from(clip(&text)),
        other => other,
    }
}

/// Drops the least important keys until the serialized detail fits, so the insert can never fail its CHECK.
fn bounded(mut detail: Map<String, Value>) -> String {
    for key in ["fields", "params", "approved", "prefix", "name"] {
        let text = Value::Object(detail.clone()).to_string();
        if text.chars().count() <= MAX_DETAIL_CHARS {
            return text;
        }
        detail.remove(key);
    }
    let text = Value::Object(detail).to_string();
    if text.chars().count() <= MAX_DETAIL_CHARS {
        text
    } else {
        "{}".to_owned()
    }
}

/// Which host capabilities an install approved, and whether it also approved local network access,
/// so the log says what an admin granted and not only that they installed.
fn insert_approvals(detail: &mut Map<String, Value>, body: &Map<String, Value>) {
    if let Some(Value::Array(approved)) = body.get("approved_host_capabilities") {
        let names: Vec<Value> = approved
            .iter()
            .filter_map(Value::as_str)
            .take(MAX_FIELDS)
            .map(|name| Value::from(clip(name)))
            .collect();
        detail.insert("approved".into(), Value::Array(names));
    }
    if body.get("approve_local_network") == Some(&Value::Bool(true)) {
        detail.insert("local_network".into(), Value::Bool(true));
    }
}

#[derive(Serialize)]
pub(crate) struct AdminChangeDto {
    id: i64,
    actor_id: Option<String>,
    pub(crate) action: String,
    pub(crate) target_id: Option<String>,
    pub(crate) detail: Value,
    created_at: i64,
    /// What the roles this row mentions are called now.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    role_names: BTreeMap<String, String>,
}

const INVITE_CODE_PREFIX_CHARS: usize = 4;

/// A live invite code is a bearer credential and this log needs only MANAGE_SERVER.
fn redact_invite_code(action: &str, target: Option<String>) -> Option<String> {
    if !action.starts_with("invite.") {
        return target;
    }
    target.map(|code| {
        let prefix: String = code.chars().take(INVITE_CODE_PREFIX_CHARS).collect();
        format!("{prefix}...")
    })
}

impl From<AdminAuditEntry> for AdminChangeDto {
    fn from(entry: AdminAuditEntry) -> Self {
        Self {
            id: entry.id,
            actor_id: entry.actor_id.map(|id| id.to_string()),
            target_id: redact_invite_code(&entry.action, entry.target_id),
            action: entry.action,
            detail: serde_json::from_str(&entry.detail)
                .unwrap_or_else(|_| Value::Object(Map::new())),
            created_at: entry.created_at,
            role_names: BTreeMap::new(),
        }
    }
}

/// These changes as `reader` may see them. Whether they may read the log at all is the caller's to check.
pub(crate) async fn as_shown_to(
    state: &AppState,
    reader: crate::ids::UserId,
    entries: Vec<AdminAuditEntry>,
) -> Result<Vec<AdminChangeDto>, ApiError> {
    let sight = redaction::Sight::of(state, reader).await?;
    let mut changes: Vec<AdminChangeDto> = entries.into_iter().map(Into::into).collect();
    for change in &mut changes {
        sight.apply(change);
    }
    Ok(changes)
}

async fn list(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Query(query): Query<Vec<(String, String)>>,
) -> Result<Json<Vec<AdminChangeDto>>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    let query = filters::parse(&query)?;
    Ok(Json(search::page(&state, ctx.user_id, query).await?))
}

#[cfg(test)]
mod tests {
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
}
