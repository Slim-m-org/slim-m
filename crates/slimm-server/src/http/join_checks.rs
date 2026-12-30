// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The settings of what a new account does before it is in, and what `/version` tells of them.

use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::get;
use axum::{Extension, Router};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE, require_manage_server};
use super::joining;
use super::version::{LinkSources, link_providers};
use crate::hub::Event;
use crate::mailer::Mailer;
use crate::store::{JoinChecks, Returning};

const BODY_LIMIT: usize = 4 * 1024;
const UNAVAILABLE: &str = "join_step_unavailable";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/join-checks", get(read).patch(change))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct JoinChecksDto {
    approval: bool,
    invite_counts: bool,
    returning: &'static str,
    returning_active: bool,
    known_account: bool,
    known_account_available: bool,
    email: bool,
    email_available: bool,
    email_failing: bool,
}

#[derive(Deserialize)]
struct ChangeRequest {
    approval: Option<bool>,
    invite_counts: Option<bool>,
    returning: Option<String>,
    known_account: Option<bool>,
    email: Option<bool>,
}

type Mail = Option<Extension<Mailer>>;

async fn answer(
    state: &AppState,
    checks: JoinChecks,
    sources: &LinkSources,
    mailer: &Mail,
) -> Result<Json<JoinChecksDto>, ApiError> {
    let policy = state.store.join_policy().await?;
    Ok(Json(JoinChecksDto {
        approval: checks.approval,
        invite_counts: checks.invite_counts,
        returning: checks.returning.as_str(),
        returning_active: checks.returning_active(policy),
        known_account: checks.known_account,
        known_account_available: can_know_accounts(state, sources).await?,
        email: checks.email,
        email_available: mailer.is_some(),
        email_failing: mailer.as_ref().is_some_and(|m| m.0.is_failing()),
    }))
}

async fn can_know_accounts(state: &AppState, sources: &LinkSources) -> Result<bool, ApiError> {
    Ok(!link_providers(sources).is_empty() && state.store.has_copied_people().await?)
}

async fn read(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    sources: LinkSources,
    mailer: Mail,
) -> Result<Json<JoinChecksDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    answer(&state, state.store.join_checks().await?, &sources, &mailer).await
}

fn unavailable(message: &'static str) -> ApiError {
    ApiError::Coded {
        status: StatusCode::CONFLICT,
        message,
        code: UNAVAILABLE,
    }
}

/// Everything is judged before the one write, so a refused request changes nothing.
async fn change(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    sources: LinkSources,
    mailer: Mail,
    Json(body): Json<ChangeRequest>,
) -> Result<Json<JoinChecksDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    let before = state.store.join_checks().await?;
    let returning = match body.returning.as_deref() {
        None => before.returning,
        Some(raw) => Returning::parse(raw)
            .ok_or(ApiError::BadRequest("returning must be auto, on or off"))?,
    };
    let checks = JoinChecks {
        approval: body.approval.unwrap_or(before.approval),
        invite_counts: body.invite_counts.unwrap_or(before.invite_counts),
        returning,
        known_account: body.known_account.unwrap_or(before.known_account),
        email: body.email.unwrap_or(before.email),
    };
    if checks.known_account && !before.known_account && !can_know_accounts(&state, &sources).await?
    {
        return Err(unavailable(
            "nothing was copied here from Discord or Slack, or accounts cannot be linked",
        ));
    }
    if checks.email && !before.email && mailer.is_none() {
        return Err(unavailable("this server cannot send mail"));
    }
    let let_in = state.store.set_join_checks(&checks).await?;
    joining::let_in_together(&state, &let_in.0).await;
    state.hub.publish(Event::SpaceSettingsChanged);
    answer(&state, checks, &sources, &mailer).await
}

/// What a new account has to expect, for the sign-up screen.
#[derive(Serialize)]
pub(crate) struct AheadDto {
    rules: bool,
    link: bool,
    email: bool,
    approval: &'static str,
    link_providers: Vec<&'static str>,
}

/// `sometimes` never says which reason it stands for.
pub(super) async fn ahead(
    state: &AppState,
    link_providers: Vec<&'static str>,
) -> anyhow::Result<AheadDto> {
    let checks = state.store.join_checks().await?;
    let policy = state.store.join_policy().await?;
    let approval = match (checks.approval, checks.invite_counts) {
        (true, false) => "always",
        (true, true) => "sometimes",
        (false, _) if checks.returning_active(policy) || checks.known_account => "sometimes",
        (false, _) => "never",
    };
    Ok(AheadDto {
        rules: state.store.join_gate().await?.enabled,
        link: checks.known_account,
        email: checks.email,
        approval,
        link_providers,
    })
}
