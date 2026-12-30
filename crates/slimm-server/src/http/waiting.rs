// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an account that waits for more than the rules may use, and its own view of the waiting.
//! Many routes check no permission, so a waiting account is held to this table before any handler
//! runs, and a route nobody listed is closed to it.

use axum::extract::{DefaultBodyLimit, MatchedPath, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, post};
use axum::{Extension, Router};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, TOTP, WRITE, public_network};
use super::joining;
use super::version::LinkSources;
use crate::hub::Event;
use crate::ids::UserId;
use crate::mailer::{Letter, Mailer};
use crate::store::{Asked, Confirmed, MailAddress, OwnStanding, RESEND_AFTER_MS};

const BODY_LIMIT: usize = 4 * 1024;

/// Everything here is about the caller's own account, or capped by their permissions as ever.
const OPEN_WHILE_WAITING: &[(&str, &str)] = &[
    ("GET", "/join/status"),
    ("POST", "/join/email"),
    ("POST", "/join/email/confirm"),
    ("GET", "/space/rules"),
    ("POST", "/space/rules/accept"),
    ("GET", "/me"),
    ("PATCH", "/me"),
    ("GET", "/me/links"),
    ("POST", "/me/links/discord/start"),
    ("POST", "/me/links/discord/complete"),
    ("DELETE", "/me/links/discord"),
    ("POST", "/me/links/slack/start"),
    ("POST", "/me/links/slack/complete"),
    ("DELETE", "/me/links/slack"),
    // Being let in is told to their devices.
    ("PUT", "/push"),
    ("DELETE", "/push"),
    ("PUT", "/push/lifecycle"),
    ("POST", "/auth/logout"),
    ("POST", "/auth/password"),
    ("GET", "/auth/totp"),
    ("POST", "/auth/totp/enrol"),
    ("POST", "/auth/totp/confirm"),
    ("POST", "/auth/totp/recovery-codes"),
    ("POST", "/auth/totp/disable"),
    ("DELETE", "/account"),
    ("POST", "/account/keep"),
    // The rules channel is the one thing the cap of a pending member leaves in sight.
    ("GET", "/channels"),
    ("GET", "/channels/{channel_id}/messages"),
];

const JOIN_PENDING: ApiError = ApiError::Coded {
    status: StatusCode::FORBIDDEN,
    message: "you are waiting to be let in",
    code: "join_pending",
};

const WRONG_CODE: ApiError = ApiError::Coded {
    status: StatusCode::BAD_REQUEST,
    message: "that code is not right, or it has run out",
    code: "email_code_wrong",
};

/// Refuses a waiting account everywhere but on the routes above.
pub(super) fn check(parts: &Parts) -> Result<(), ApiError> {
    let route = parts
        .extensions
        .get::<MatchedPath>()
        .map(MatchedPath::as_str)
        .unwrap_or_default();
    let method = match parts.method.as_str() {
        "HEAD" => "GET",
        other => other,
    };
    match OPEN_WHILE_WAITING.contains(&(method, route)) {
        true => Ok(()),
        false => Err(JOIN_PENDING),
    }
}

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/join/status", get(status))
        .route("/join/email", post(send_code))
        .route("/join/email/confirm", post(confirm))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct StatusDto {
    waiting: bool,
    steps: Vec<&'static str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    since: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    expires_at: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    link: Option<LinkDto>,
    #[serde(skip_serializing_if = "Option::is_none")]
    email: Option<EmailDto>,
}

#[derive(Serialize)]
struct LinkDto {
    providers: Vec<&'static str>,
    not_found: bool,
}

#[derive(Serialize)]
struct EmailDto {
    available: bool,
    code_sent: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    code_expires_at: Option<i64>,
}

impl StatusDto {
    /// The reasons a person waits for approval stay out: every one of them reads `approval`.
    fn new(standing: &OwnStanding, providers: Vec<&'static str>, can_mail: bool) -> Self {
        let steps = standing.steps;
        let is_stuck =
            steps.link && (standing.not_found || providers.is_empty()) || steps.email && !can_mail;
        let open = [
            (steps.rules, "rules"),
            (steps.link, "link"),
            (steps.email, "email"),
            (steps.approval || steps.returning || is_stuck, "approval"),
        ];
        Self {
            waiting: steps.any(),
            steps: open
                .into_iter()
                .filter_map(|(is_open, name)| is_open.then_some(name))
                .collect(),
            since: steps.any().then_some(standing.since),
            expires_at: standing.expires_at,
            link: steps.link.then_some(LinkDto {
                providers,
                not_found: standing.not_found,
            }),
            email: steps.email.then_some(EmailDto {
                available: can_mail,
                code_sent: standing.code_expires_at.is_some(),
                code_expires_at: standing.code_expires_at,
            }),
        }
    }
}

async fn own_status(
    state: &AppState,
    user: UserId,
    sources: &LinkSources,
    can_mail: bool,
) -> Result<Json<StatusDto>, ApiError> {
    let standing = state.store.own_join_standing(user).await?;
    let providers = super::version::link_providers(sources);
    Ok(Json(StatusDto::new(&standing, providers, can_mail)))
}

async fn status(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    sources: LinkSources,
    mailer: Option<Extension<Mailer>>,
) -> Result<Json<StatusDto>, ApiError> {
    own_status(&state, ctx.user_id, &sources, mailer.is_some()).await
}

#[derive(Deserialize)]
struct SendRequest {
    address: String,
}

#[derive(Serialize)]
struct SentDto {
    expires_at: i64,
    resend_after_seconds: i64,
}

/// The one answer for an address that is free, taken, or had its mails for today.
async fn send_code(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    parts: Parts,
    mailer: Option<Extension<Mailer>>,
    Json(body): Json<SendRequest>,
) -> Result<(StatusCode, Json<SentDto>), ApiError> {
    let Some(Extension(mailer)) = mailer else {
        return Err(ApiError::NotConfigured("this server cannot send mail"));
    };
    let address = MailAddress::parse(&body.address).ok_or(ApiError::BadRequest(
        "that is not a mail address we can use",
    ))?;
    let space = state.store.deployment_name().await?;
    let network = public_network(&parts, &state.limiter);
    let asked = state
        .store
        .ask_join_code(ctx.user_id, &address, network.as_deref());
    let expires_at = match asked.await? {
        Asked::Send { code, expires_at } => {
            mailer.send(&address, code_letter(&space, code.as_str()));
            expires_at
        }
        Asked::Taken { expires_at } => {
            mailer.send(&address, taken_letter(&space));
            expires_at
        }
        Asked::Quiet { expires_at } => expires_at,
        Asked::NotOpen => {
            return Err(ApiError::Coded {
                status: StatusCode::CONFLICT,
                message: "there is no mail address to confirm",
                code: "join_step_closed",
            });
        }
        Asked::TooSoon { retry_after_ms } => {
            return Err(ApiError::Later {
                status: StatusCode::TOO_MANY_REQUESTS,
                message: "too many codes were asked for, try again later",
                code: "email_code_later",
                retry_after_seconds: retry_after_ms.div_euclid(1000) + 1,
            });
        }
    };
    let sent = SentDto {
        expires_at,
        resend_after_seconds: RESEND_AFTER_MS / 1000,
    };
    Ok((StatusCode::ACCEPTED, Json(sent)))
}

/// The name on one line: an administrator chose it, and the mail goes to a stranger.
fn plain_name(space: &str) -> String {
    space
        .chars()
        .filter(|c| !c.is_control() && !crate::hidden_chars::is_hidden_char(*c))
        .collect()
}

fn code_letter(space: &str, code: &str) -> Letter {
    Letter {
        subject: "Your code",
        body: format!(
            "Your code for {space} is {code}.\n\n\
             Enter it in the app within 15 minutes.\n\
             If you did not ask for it, do nothing. Somebody may have mistyped their address.\n",
            space = plain_name(space),
        ),
    }
}

fn taken_letter(space: &str) -> Letter {
    Letter {
        subject: "This address is in use",
        body: format!(
            "Somebody wanted to join {space} with this address, and it belongs to an account there \
             already.\n\nIf it was you, sign in to that account instead.\n\
             If it was not, do nothing.\n",
            space = plain_name(space),
        ),
    }
}

#[derive(Deserialize)]
struct ConfirmRequest {
    code: String,
}

async fn confirm(
    AuthedLimited(ctx): AuthedLimited<TOTP>,
    State(state): State<AppState>,
    sources: LinkSources,
    mailer: Option<Extension<Mailer>>,
    Json(body): Json<ConfirmRequest>,
) -> Result<Json<StatusDto>, ApiError> {
    let code: String = body
        .code
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .take(16)
        .collect();
    match state.store.confirm_join_code(ctx.user_id, &code).await? {
        Confirmed::Done { let_in: true } => joining::let_in(&state, &[ctx.user_id]).await,
        Confirmed::Done { let_in: false } => state.hub.publish(Event::JoinRequestsChanged),
        Confirmed::Wrong => return Err(WRONG_CODE),
        Confirmed::Taken => {
            return Err(ApiError::Coded {
                status: StatusCode::CONFLICT,
                message: "that address belongs to another account here",
                code: "email_taken",
            });
        }
    }
    own_status(&state, ctx.user_id, &sources, mailer.is_some()).await
}
