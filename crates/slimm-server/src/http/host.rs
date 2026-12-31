// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the owner of this Space has whoever hosts it do: copying a Discord server with their bot,
//! the page about the plan, and the way back in after a lost password. The app asks here and the
//! server asks the host (`crate::host_line`), so nothing is signed in anew.

use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use axum::{Extension, Router};
use serde::{Deserialize, Serialize};
use serde_json::json;

use super::AppState;
use super::discord_imports::{for_owner, snowflake};
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, PASSWORD, WRITE};
use super::link_handoff::link_discord;
use super::linked_accounts::{DiscordLinks, DiscordUser};
use super::reauth::{require_current_code, require_password};
use crate::host_line::{self, HostLine, Notes, Page, Person, Refused};
use crate::hub::Event;
use crate::store::SessionContext;

/// Room for the text of a post, however it is escaped.
const BODY_LIMIT: usize = 16 * 1024;
/// As long as a message on Discord may be.
const LONGEST_POST: usize = 2000;
/// The note about [`crate::store::Store::lost_second_step`].
const SECOND_STEP_OFF: &str = "second_step_off";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/host", get(show))
        .route("/host/page", post(page))
        .route("/host/trip", post(trip))
        .route("/host/server", post(choose).delete(let_go))
        .route("/host/ask", post(ask).delete(end_ask))
        .route("/host/start", post(start))
        .route("/host/me", post(me).delete(forget))
        .route("/host/look", post(look))
        .route("/host/reset", post(answer_reset))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

type Line = Option<Extension<HostLine>>;
type Shown = Result<Json<HostDto>, ApiError>;

impl From<Refused> for ApiError {
    fn from(refused: Refused) -> Self {
        let code = refused.code();
        let (status, message) = match refused {
            Refused::Because(_) => (StatusCode::CONFLICT, "the host did not do that"),
            Refused::Wait { seconds } => {
                return Self::Later {
                    status: StatusCode::TOO_MANY_REQUESTS,
                    message: "the host was asked too often",
                    code,
                    retry_after_seconds: seconds.min(3600) as i64,
                };
            }
            Refused::Away => (StatusCode::SERVICE_UNAVAILABLE, "the host does not answer"),
        };
        Self::Coded {
            status,
            message,
            code,
        }
    }
}

/// The question whether it was the owner who wants a new password.
#[derive(Serialize)]
struct ResetDto {
    asked_at: i64,
    /// From then on it goes on without an answer.
    open_at: i64,
}

#[derive(Serialize)]
struct HostDto {
    #[serde(flatten)]
    host: host_line::State,
    reset: Option<ResetDto>,
    /// The host did not answer, so nothing but what this server knows itself is here.
    is_away: bool,
}

/// The line, for the owner of this Space only.
async fn line_for(
    state: &AppState,
    caller: &SessionContext,
    line: Line,
) -> Result<HostLine, ApiError> {
    let Extension(line) = line.ok_or(ApiError::NotFound("nobody hosts this server"))?;
    for_owner(state, caller).await?;
    Ok(line)
}

/// What the host said and what this server knows itself.
async fn with_ours(
    state: &AppState,
    caller: &SessionContext,
    said: Option<host_line::State>,
) -> Result<HostDto, ApiError> {
    let is_away = said.is_none();
    let mut host = said.unwrap_or_default();
    if state.store.lost_second_step(caller.user_id).await? {
        let notes = host.notes.get_or_insert_with(Notes::default);
        notes.add(SECOND_STEP_OFF);
    }
    let question = state.store.owner_reset_question(caller.user_id).await?;
    Ok(HostDto {
        host,
        reset: question.map(|it| ResetDto {
            asked_at: it.asked_at,
            open_at: it.open_from,
        }),
        is_away,
    })
}

async fn show(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    line: Line,
) -> Shown {
    let line = line_for(&state, &ctx, line).await?;
    let said = line.ask("state", ctx.user_id, json!({})).await.ok();
    Ok(Json(with_ours(&state, &ctx, said).await?))
}

/// Asks for `what` and answers how things stand after it.
async fn done(
    state: &AppState,
    ctx: &SessionContext,
    line: Line,
    (what, more): (&str, serde_json::Value),
) -> Shown {
    let line = line_for(state, ctx, line).await?;
    let said = line.ask(what, ctx.user_id, more).await?;
    Ok(Json(with_ours(state, ctx, Some(said)).await?))
}

async fn shown_name(state: &AppState, ctx: &SessionContext) -> Result<String, ApiError> {
    let profile = state.store.user_profile(ctx.user_id).await?;
    Ok(profile.map(|it| it.display_name).unwrap_or_default())
}

#[derive(Deserialize)]
struct PageBody {
    password: Option<String>,
    /// Required only while two-factor is on.
    code: Option<String>,
}

/// The page about the plan, which opens once.
async fn page(
    AuthedLimited(ctx): AuthedLimited<PASSWORD>,
    State(state): State<AppState>,
    line: Line,
    Json(body): Json<PageBody>,
) -> Result<Json<Page>, ApiError> {
    let line = line_for(&state, &ctx, line).await?;
    require_password(&state, ctx.user_id, body.password.as_deref()).await?;
    require_current_code(&state, ctx.user_id, body.code.as_deref()).await?;
    let name = shown_name(&state, &ctx).await?;
    let page = line.ask("page", ctx.user_id, json!({ "name": name }));
    Ok(Json(page.await?))
}

#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum Purpose {
    Bring,
    WayBack,
    Post,
}

#[derive(Deserialize)]
struct TripBody {
    #[serde(rename = "for")]
    purpose: Purpose,
    /// What to post, for `post` only.
    text: Option<String>,
}

async fn trip(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
    Json(body): Json<TripBody>,
) -> Result<Json<Page>, ApiError> {
    let line = line_for(&state, &ctx, line).await?;
    let text = body.text.as_deref().map(str::trim).unwrap_or_default();
    let more = match body.purpose == Purpose::Post {
        true if text.is_empty() || text.chars().count() > LONGEST_POST => {
            return Err(ApiError::BadRequest("a post has 1 to 2000 characters"));
        }
        true => json!({ "for": body.purpose, "text": text }),
        false => json!({ "for": body.purpose }),
    };
    Ok(Json(line.ask("trip", ctx.user_id, more).await?))
}

#[derive(Deserialize)]
struct ServerBody {
    guild: String,
}

async fn choose(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
    Json(body): Json<ServerBody>,
) -> Shown {
    let guild = snowflake(&body.guild)?.to_string();
    done(&state, &ctx, line, ("server", json!({ "guild": guild }))).await
}

async fn let_go(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
) -> Shown {
    done(&state, &ctx, line, ("let-go", json!({}))).await
}

/// The link with which the owner of the Discord server agrees.
async fn ask(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
) -> Shown {
    let name = shown_name(&state, &ctx).await?;
    let more = json!({ "is_on": true, "name": name });
    done(&state, &ctx, line, ("ask", more)).await
}

async fn end_ask(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
) -> Shown {
    let more = json!({ "is_on": false, "name": "" });
    done(&state, &ctx, line, ("ask", more)).await
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum Files {
    All,
    Newest,
    None,
}

#[derive(Deserialize)]
struct StartBody {
    files: Files,
    /// Compress the pictures and do not keep what was sent; absent for the originals.
    #[serde(default)]
    optimize_files: bool,
}

async fn start(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
    Json(body): Json<StartBody>,
) -> Shown {
    let mut more = json!({ "files": body.files });
    if body.optimize_files {
        more["optimize_files"] = json!(true);
    }
    done(&state, &ctx, line, ("start", more)).await
}

async fn look(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
) -> Shown {
    done(&state, &ctx, line, ("look", json!({}))).await
}

#[derive(Deserialize)]
struct MeBody {
    is_me: bool,
    /// As `came` had it, so that no yes reaches somebody who came later.
    which: Option<String>,
    /// Required once there is a way back, which a yes replaces.
    password: Option<String>,
}

/// Whether whoever came back from Discord is the owner. A yes also links that account, so that
/// what it wrote there becomes theirs.
async fn me(
    AuthedLimited(ctx): AuthedLimited<PASSWORD>,
    State(state): State<AppState>,
    line: Line,
    discord: Option<Extension<DiscordLinks>>,
    Json(body): Json<MeBody>,
) -> Shown {
    let line = line_for(&state, &ctx, line).await?;
    if body.is_me {
        let now: host_line::State = line.ask("state", ctx.user_id, json!({})).await?;
        if now.way_back.is_some() {
            require_password(&state, ctx.user_id, body.password.as_deref()).await?;
        }
    }
    let mut answer = json!({ "is_me": body.is_me });
    if let Some(which) = &body.which {
        answer["which"] = json!(which);
    }
    let said: Person<DiscordUser> = line.ask("me", ctx.user_id, answer).await?;
    if let Some(who) = said.person.filter(|_| body.is_me) {
        link_discord(&state, &ctx, discord, who.into()).await?;
    }
    Ok(Json(with_ours(&state, &ctx, Some(said.state)).await?))
}

#[derive(Deserialize)]
struct ForgetBody {
    password: Option<String>,
}

/// Takes the way back away.
async fn forget(
    AuthedLimited(ctx): AuthedLimited<PASSWORD>,
    State(state): State<AppState>,
    line: Line,
    Json(body): Json<ForgetBody>,
) -> Shown {
    line_for(&state, &ctx, line.clone()).await?;
    require_password(&state, ctx.user_id, body.password.as_deref()).await?;
    done(&state, &ctx, line, ("forget", json!({}))).await
}

#[derive(Deserialize)]
struct AnswerBody {
    is_me: bool,
}

/// The owner's answer to a new password they may not have asked for.
async fn answer_reset(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    line: Line,
    Json(body): Json<AnswerBody>,
) -> Result<StatusCode, ApiError> {
    line_for(&state, &ctx, line).await?;
    let owner = ctx.user_id;
    if !state.store.answer_owner_reset(owner, body.is_me).await? {
        return Err(Refused::Because("not_now").into());
    }
    state.hub.publish(Event::HostChanged { user_id: owner });
    Ok(StatusCode::NO_CONTENT)
}
