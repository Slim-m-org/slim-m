// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "This was me": asking for a copied account, and the administrators' answers (decision 0165).

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::discord_claims::may_issue;
use super::error::ApiError;
use super::extract::{
    AUTHED_READ, AuthedLimited, CLAIM_CODE, Json, Query, WRITE, require_base_permission,
};
use super::joining::profile_changed;
use super::messages::parse_uuid;
use super::space_owner::turn_for;
use crate::admin_alerts::{Notifier, settle_claim_requests};
use crate::discord::import;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::discord_import::{NoAnswer, NoClaim, NoRequest, OldPlace};

const BODY_LIMIT: usize = 4 * 1024;
const NOT_WAITING: ApiError = ApiError::NotFound("that request does not wait any more");

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/me/claim-request", get(mine).post(ask).delete(close))
        .route("/claim-requests", get(list))
        .route("/claim-requests/people/{person_id}", get(more))
        .route("/claim-requests/{request_id}/answer", post(answer))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

impl From<NoRequest> for ApiError {
    fn from(why: NoRequest) -> Self {
        match why {
            NoRequest::NotOpen => Self::NotFound("nobody can be claimed under that id"),
            NoRequest::AskedAlready => Self::Conflict("you have asked for another account already"),
            NoRequest::TooOften => Self::Conflict("that is enough for today, ask again tomorrow"),
            NoRequest::MayNot(why) => why.into(),
            NoRequest::Internal(err) => err.into(),
        }
    }
}

impl From<NoAnswer> for ApiError {
    fn from(why: NoAnswer) -> Self {
        match why {
            NoAnswer::NotWaiting => NOT_WAITING,
            NoAnswer::MemberLeft => Self::Conflict("that member is not here any more"),
            NoAnswer::NotOpen(why) => why.into(),
            NoAnswer::MayNot(NoClaim::LinkedToAnother) => Self::Conflict(
                "that member has linked an account that is not that person's, they have to unlink it first",
            ),
            NoAnswer::MayNot(why) => match why.into() {
                Self::Internal => Self::Internal,
                _ => Self::Conflict("that member cannot take an old account, or has another one"),
            },
            NoAnswer::Internal(err) => err.into(),
        }
    }
}

#[derive(Serialize)]
struct OwnRequestDto {
    person_id: String,
    display_name: String,
    /// `waiting`, `accepted`, `declined` or `gone`.
    state: String,
    created_at: i64,
}

#[derive(Serialize)]
struct MineDto {
    request: Option<OwnRequestDto>,
    /// Where people who can still be claimed were copied from; empty when there are none.
    claimable_from: Vec<&'static str>,
    copied_from: Vec<OldPlaceDto>,
}

/// A place this Space was copied from. Only members are told, never `/version`.
#[derive(Serialize)]
struct OldPlaceDto {
    service: String,
    name: String,
    /// Null until the caller is somebody from there.
    claimed: Option<ClaimedDto>,
}

#[derive(Serialize)]
struct ClaimedDto {
    /// Null when nobody counted.
    messages: Option<i64>,
}

impl From<OldPlace> for OldPlaceDto {
    fn from(place: OldPlace) -> Self {
        let claimed = place.claimed.map(|claimed| ClaimedDto {
            messages: claimed.messages,
        });
        Self {
            service: place.service,
            name: place.name,
            claimed,
        }
    }
}

async fn own(state: &AppState, member: UserId) -> Result<Json<MineDto>, ApiError> {
    let request = state.store.own_claim_request(member).await?;
    let request = request.map(|request| OwnRequestDto {
        person_id: request.person_id.to_string(),
        display_name: request.display_name,
        state: request.state,
        created_at: request.created_at,
    });
    let claimable_from = state.store.claimable_origins().await?;
    let copied_from = state.store.old_places(member).await?;
    Ok(Json(MineDto {
        request,
        claimable_from,
        copied_from: copied_from.into_iter().map(Into::into).collect(),
    }))
}

async fn mine(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<MineDto>, ApiError> {
    own(&state, ctx.user_id).await
}

#[derive(Deserialize)]
struct AskBody {
    person_id: String,
}

async fn ask(
    AuthedLimited(ctx): AuthedLimited<CLAIM_CODE>,
    State(state): State<AppState>,
    Json(body): Json<AskBody>,
) -> Result<Json<MineDto>, ApiError> {
    let person = UserId(parse_uuid(&body.person_id)?);
    state.store.ask_to_be(ctx.user_id, person).await?;
    settle_claim_requests(&Notifier::from_state(&state)).await;
    own(&state, ctx.user_id).await
}

async fn close(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    state.store.close_claim_request(ctx.user_id).await?;
    settle_claim_requests(&Notifier::from_state(&state)).await;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Serialize)]
struct AskerDto {
    user_id: String,
    username: String,
    display_name: String,
    avatar_updated_at: Option<i64>,
    /// When their account was made.
    created_at: i64,
}

#[derive(Serialize)]
struct PersonDto {
    user_id: String,
    username: String,
    display_name: String,
    messages: i64,
}

/// What the caller has to bring for a yes to their own request.
#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Needs {
    /// They are the only administrator.
    Password,
    AnotherAdministrator,
}

async fn needs(state: &AppState, by: UserId, member: UserId) -> Result<Option<Needs>, ApiError> {
    if by != member {
        return Ok(None);
    }
    Ok(Some(match state.store.count_administrators().await? {
        0 | 1 => Needs::Password,
        _ => Needs::AnotherAdministrator,
    }))
}

#[derive(Serialize)]
struct RequestDto {
    id: String,
    member: AskerDto,
    created_at: i64,
    needs: Option<Needs>,
}

/// Who asks for one person, as far as they were loaded.
#[derive(Serialize)]
struct RequestsDto {
    requests: Vec<RequestDto>,
    next: Option<String>,
}

#[derive(Serialize)]
struct AskedForDto {
    person: PersonDto,
    /// All who ask for them, shown here or not.
    waiting: i64,
    #[serde(flatten)]
    asking: RequestsDto,
}

#[derive(Serialize)]
struct PeopleDto {
    people: Vec<AskedForDto>,
    next: Option<String>,
}

#[derive(Deserialize)]
struct AfterQuery {
    after: Option<String>,
}

impl AfterQuery {
    fn read(&self) -> Result<Option<uuid::Uuid>, ApiError> {
        self.after.as_deref().map(parse_uuid).transpose()
    }
}

async fn asking(
    state: &AppState,
    by: UserId,
    person: UserId,
    after: Option<uuid::Uuid>,
) -> Result<RequestsDto, ApiError> {
    let part = state.store.who_asks_for(person, after).await?;
    let mut requests = Vec::with_capacity(part.items.len());
    for request in part.items {
        requests.push(RequestDto {
            id: request.id.to_string(),
            needs: needs(state, by, request.member_id).await?,
            member: AskerDto {
                user_id: request.member_id.to_string(),
                username: request.member_username,
                display_name: request.member_name,
                avatar_updated_at: request.member_avatar_updated_at,
                created_at: request.member_since,
            },
            created_at: request.created_at,
        });
    }
    Ok(RequestsDto {
        requests,
        next: part.next.map(|next| next.to_string()),
    })
}

async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Query(query): Query<AfterQuery>,
) -> Result<Json<PeopleDto>, ApiError> {
    require_base_permission(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    let part = state.store.people_asked_for(query.read()?).await?;
    let mut people = Vec::with_capacity(part.items.len());
    for person in part.items {
        people.push(AskedForDto {
            asking: asking(&state, ctx.user_id, person.person_id, None).await?,
            waiting: person.waiting,
            person: PersonDto {
                user_id: person.person_id.to_string(),
                username: person.username,
                display_name: person.display_name,
                messages: person.messages,
            },
        });
    }
    Ok(Json(PeopleDto {
        people,
        next: part.next.map(|next| next.to_string()),
    }))
}

/// The rest of those who ask for one person.
async fn more(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(person_id): Path<String>,
    State(state): State<AppState>,
    Query(query): Query<AfterQuery>,
) -> Result<Json<RequestsDto>, ApiError> {
    require_base_permission(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    let person = UserId(parse_uuid(&person_id)?);
    let part = asking(&state, ctx.user_id, person, query.read()?).await?;
    Ok(Json(part))
}

#[derive(Deserialize)]
struct AnswerBody {
    accept: bool,
    /// Only for a yes of the only administrator to their own request.
    password: Option<String>,
}

#[derive(Serialize)]
struct AnsweredDto {
    /// Roles that an administrator still has to give, because they have power over others.
    held_back: Vec<String>,
}

/// Yes needs the rank a claim code needs, and somebody else than who asked, or the password of
/// the only administrator there is. No needs only an administrator.
async fn answer(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(request_id): Path<String>,
    State(state): State<AppState>,
    Json(body): Json<AnswerBody>,
) -> Result<Json<AnsweredDto>, ApiError> {
    let request = parse_uuid(&request_id)?;
    if may_answer(&state, ctx.user_id, request, body.accept).await? == Some(Needs::Password) {
        super::reauth::require_password(&state, ctx.user_id, body.password.as_deref()).await?;
    }
    let (judge, turn) = turn_for(&state, &ctx).await?;
    may_answer(&judge, ctx.user_id, request, body.accept).await?;
    let parties = judge.store.claim_request_parties(request).await?;
    let held_back = if body.accept {
        let done = judge.store.accept_claim_request(turn, ctx.user_id, request);
        let (member, claim) = done.await?;
        import::announce_claim(&state, member, claim).await
    } else {
        let done = judge
            .store
            .decline_claim_request(turn, ctx.user_id, request);
        done.await?;
        // What their app listens to for the answer; an accepted claim sends the same.
        if let Some((member, _)) = parties {
            profile_changed(&state, member).await;
        }
        Vec::new()
    };
    settle_claim_requests(&Notifier::from_state(&state)).await;
    Ok(Json(AnsweredDto { held_back }))
}

/// Answers what else a yes needs, so that the password is asked for outside the turn.
async fn may_answer(
    state: &AppState,
    by: UserId,
    request: uuid::Uuid,
    is_yes: bool,
) -> Result<Option<Needs>, ApiError> {
    require_base_permission(state, by, Permissions::ADMINISTRATOR).await?;
    let parties = state.store.claim_request_parties(request).await?;
    let (member, person) = parties.ok_or(NOT_WAITING)?;
    if !is_yes {
        return Ok(None);
    }
    may_issue(state, by, person).await?;
    match needs(state, by, member).await? {
        Some(Needs::AnotherAdministrator) => Err(ApiError::ForbiddenBecause(
            "you asked for this account yourself, so another administrator has to say yes",
        )),
        needs => Ok(needs),
    }
}
