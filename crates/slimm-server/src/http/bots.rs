// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Provisioning bots, gated on MANAGE_SERVER, plus their managed role and
//! permission declaration. See `docs/decisions/0028-bot-accounts.md`.
//!
//! The token is returned exactly once, by [`create`], and unrecoverable
//! afterwards.

use super::space_owner::turn_for;
use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::{get, patch, post};
use serde::{Deserialize, Deserializer, Serialize};

use super::AppState;
use super::auth::{validate_label, validate_username};
use super::error::ApiError;
use super::escalation::escalation_guard;
use super::extract::{
    Authed, AuthedLimited, Bytes, Json, Query, WRITE, enforce, require_human, require_manage_server,
};
use super::messages::parse_uuid;
use super::participant::{Participant, require_not_timed_out};
use super::post_commit::run_to_completion;
use super::reauth::{password_in_body, require_password_for_admin_token};
use super::role_ladder::Ladder;
use super::roles::grantable;
use crate::discord::sign_in::discord_shape;
use crate::hub::Event;
use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{
    Bot, CreateBotError, DiscordRight, DiscordRights, ReissueError, Role, SetBotPrefixError,
    UpdateBotPermissionsError, validate_bot_prefix,
};

const BODY_LIMIT: usize = 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/bots", get(list).post(create))
        .route("/bots/suggested-prefix", get(suggested_prefix))
        .route(
            "/bots/{bot_id}/revoke",
            post(revoke).layer(from_fn(run_to_completion)),
        )
        .route(
            "/bots/{bot_id}/token",
            post(reissue_token).layer(from_fn(run_to_completion)),
        )
        .route(
            "/bots/{bot_id}/permissions",
            patch(set_permissions).layer(from_fn(run_to_completion)),
        )
        .route("/bots/{bot_id}/prefix", patch(set_prefix))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct CreateBotDto {
    username: String,
    display_name: Option<String>,
    /// The bot's managed-role grant. Defaults to none.
    #[serde(default)]
    permissions: i64,
    /// Rights Discord has and this server has not, which its Discord-compatible API honours.
    #[serde(default)]
    discord_rights: Vec<DiscordRight>,
    /// The prefix this bot answers to; a free one is picked when absent.
    prefix: Option<String>,
    /// The caller's own password, needed only for a bot that will hold ADMINISTRATOR.
    #[serde(default)]
    password: Option<String>,
}

#[derive(Serialize)]
struct SuggestedPrefixDto {
    prefix: String,
}

#[derive(Deserialize)]
struct SetBotPermissionsRequest {
    permissions: i64,
    /// As on [`CreateBotDto`]; absent leaves them as they are.
    #[serde(default, deserialize_with = "a_list")]
    discord_rights: Option<Vec<DiscordRight>>,
    /// As on [`CreateBotDto`]: needed only when the bot will hold ADMINISTRATOR.
    #[serde(default)]
    password: Option<String>,
}

/// Refuses null, which could mean either nothing or no change.
fn a_list<'de, D: Deserializer<'de>>(from: D) -> Result<Option<Vec<DiscordRight>>, D::Error> {
    Vec::deserialize(from).map(Some)
}

#[derive(Deserialize)]
struct SetBotPrefixRequest {
    prefix: String,
}

#[derive(Deserialize)]
struct ListBotsParams {
    #[serde(default)]
    include_removed: bool,
}

#[derive(Serialize)]
struct BotDto {
    user_id: String,
    username: String,
    display_name: String,
    created_at: i64,
    /// Absent once revoked, so a reader can see at a glance that this bot can
    /// no longer act.
    token_name: Option<String>,
    token_last_used_at: Option<i64>,
    /// The bot's managed role. `None` once revoked.
    role_id: Option<String>,
    /// What that role currently grants; `0` once revoked.
    permissions: i64,
    /// The prefix assigned to this bot; absent until one is assigned or adopted.
    #[serde(skip_serializing_if = "Option::is_none")]
    prefix: Option<String>,
    /// What it may do through the Discord-compatible API beside its role.
    discord_rights: Vec<DiscordRight>,
    /// The bot has a live WebSocket right now; a hidden bot still counts.
    online: bool,
}

impl BotDto {
    fn new(bot: Bot, online: bool) -> Self {
        Self {
            online,
            user_id: bot.user_id.to_string(),
            username: bot.username,
            display_name: bot.display_name,
            created_at: bot.created_at,
            token_name: bot.token_name,
            token_last_used_at: bot.token_last_used_at,
            role_id: bot.role_id.map(|id| id.to_string()),
            permissions: bot.permissions.bits(),
            prefix: bot.prefix,
            discord_rights: bot.discord_rights.list(),
        }
    }
}

fn bot_dto(state: &AppState, bot: Bot) -> BotDto {
    let online = state.hub.presence().is_connected(bot.user_id);
    BotDto::new(bot, online)
}

/// A created bot, with its token. The only response that ever carries one.
#[derive(Serialize)]
struct NewBotDto {
    bot: BotDto,
    token: String,
    /// The same token in the shape of a Discord one, for a bot written for Discord; `None` where
    /// those cannot connect.
    discord_token: Option<String>,
}

impl NewBotDto {
    /// Cannot fail: the token exists by now and is shown this once.
    async fn new(state: &AppState, bot: Bot, token: String) -> Self {
        let shaped = match state.hub.listening_bots().is_closed() {
            true => Ok(None),
            false => discord_shape(&state.store, bot.user_id, &token).await,
        };
        Self {
            discord_token: shaped.unwrap_or_else(|error| {
                tracing::warn!(%error, "no Discord shape for a new bot token");
                None
            }),
            bot: bot_dto(state, bot),
            token,
        }
    }
}

async fn caller_granted(state: &AppState, user_id: UserId) -> Result<Permissions, ApiError> {
    Ok(state.store.granted_base_permissions(user_id).await?)
}

/// A bot is only manageable by someone who already holds every bit its roles grant and who
/// outranks it on the role ladder, since its token acts with all of it. Module principals
/// have no token record and a connector's is managed from the Dock, so neither is a bot here.
pub(super) async fn guard_over_bot(
    state: &AppState,
    caller: UserId,
    bot_id: UserId,
) -> Result<(Ladder, Option<Role>), ApiError> {
    if !state.store.is_bot_account(bot_id).await? {
        return Err(ApiError::NotFound("no such bot"));
    }
    let held = state.store.granted_base_permissions(bot_id).await?;
    escalation_guard(caller_granted(state, caller).await?, held)?;
    let ladder = Ladder::of(state, caller).await?;
    ladder.reach_member(state, bot_id).await?;
    Ok((ladder, state.store.role_for_bot(bot_id).await?))
}

async fn list(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Query(params): Query<ListBotsParams>,
) -> Result<Json<Vec<BotDto>>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    let bots = state.store.list_bots(params.include_removed).await?;
    Ok(Json(
        bots.into_iter().map(|bot| bot_dto(&state, bot)).collect(),
    ))
}

/// What a bot created without a prefix gets: the released bot library hardcodes it.
const DEFAULT_BOT_PREFIX: &str = "!";

/// A prefix no live bot holds, for the create form to offer.
async fn suggested_prefix(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<SuggestedPrefixDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    Ok(Json(SuggestedPrefixDto {
        prefix: state.store.suggest_bot_prefix().await?,
    }))
}

/// Bot names follow the same rules a person's username does, so a bot is
/// mentionable and addressable exactly as any member is. That means calling
/// registration's own validators rather than restating them here: the inline
/// copies this replaced checked length and charset only, so a bot could hold a
/// reserved `@everyone`/`@here` name and a display name carrying a
/// right-to-left override that a person is refused at register and at `/me`.
async fn create(
    State(state): State<AppState>,
    Participant(ctx): Participant<WRITE>,
    Json(body): Json<CreateBotDto>,
) -> Result<(StatusCode, Json<NewBotDto>), ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    require_human(&state, ctx.user_id).await?;

    let username = body.username.trim();
    validate_username(username)?;
    let display_name = body
        .display_name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .unwrap_or(username);
    validate_label(display_name, "display_name must be 1 to 64 characters")?;

    // Effective, like `http::roles::create`'s identical read; see this file's own doc.
    let caller_effective = state.store.base_permissions(ctx.user_id).await?;
    let permissions = grantable(caller_effective, body.permissions)?;
    let rights = DiscordRights::from_iter(body.discord_rights);
    if !rights.may_be_given(DiscordRights::default(), caller_effective) {
        return Err(ApiError::Forbidden);
    }
    let shared_grant = reach_new_bot(&state, ctx.user_id).await?;
    require_password_for_admin_token(
        &state,
        ctx.user_id,
        permissions.union(shared_grant),
        body.password.as_deref(),
    )
    .await?;

    let prefix = match body.prefix.as_deref().map(str::trim) {
        Some(prefix) => {
            validate_bot_prefix(prefix).map_err(ApiError::BadRequest)?;
            prefix.to_owned()
        }
        None => DEFAULT_BOT_PREFIX.to_owned(),
    };

    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_server(&judging, ctx.user_id).await?;
    require_not_timed_out(&judging, ctx.user_id).await?;
    let now_held = judging.store.base_permissions(ctx.user_id).await?;
    grantable(now_held, body.permissions)?;
    if !rights.may_be_given(DiscordRights::default(), now_held) {
        return Err(ApiError::Forbidden);
    }
    if reach_new_bot(&judging, ctx.user_id).await? != shared_grant {
        return Err(ApiError::Conflict("the Bots role just changed"));
    }
    match state
        .store
        .create_bot_with_prefix_in(
            turn,
            username,
            display_name,
            (permissions, rights),
            ctx.user_id,
            Some(&prefix),
        )
        .await
    {
        Ok(new_bot) => Ok((
            StatusCode::CREATED,
            Json(NewBotDto::new(&state, new_bot.bot, new_bot.token).await),
        )),
        Err(CreateBotError::UsernameTaken) => Err(ApiError::Conflict("that username is taken")),
        Err(CreateBotError::Internal(err)) => Err(err.into()),
    }
}

/// Refuses unless `caller` may make a bot, and says what the shared Bots role would hand it.
async fn reach_new_bot(state: &AppState, caller: UserId) -> Result<Permissions, ApiError> {
    let shared = state
        .store
        .list_roles()
        .await?
        .into_iter()
        .find(|role| role.is_bots_role);
    // The new bot holds the shared Bots role, and its own role starts at the bottom.
    Ladder::of(state, caller)
        .await?
        .reach_role(shared.as_ref().map_or(0, |role| role.position.max(0)))?;
    let shared_grant = shared.map_or(Permissions::NONE, |role| role.permissions);
    escalation_guard(caller_granted(state, caller).await?, shared_grant)?;
    Ok(shared_grant)
}

/// Revokes a bot's token and session. The account and its roles stay.
async fn revoke(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Path(bot_id): Path<String>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let bot_id = UserId(parse_uuid(&bot_id)?);
    // A bot may always turn itself off, which is how one leaves; a connector is its module's.
    let is_own = ctx.user_id == bot_id && ctx.connector.is_none();
    if !is_own {
        require_manage_server(&state, ctx.user_id).await?;
    }
    let (judging, turn) = turn_for(&state, &ctx).await?;
    if !is_own {
        require_manage_server(&judging, ctx.user_id).await?;
        guard_over_bot(&judging, ctx.user_id, bot_id).await?;
    }
    let Some(revoked) = state.store.revoke_bot_in(turn, bot_id, ctx.user_id).await? else {
        return Err(ApiError::NotFound("no such bot"));
    };
    super::session_revocation::sessions_revoked(&state, bot_id, &revoked);
    Ok(StatusCode::NO_CONTENT)
}

/// Replaces a bot's token for an administrator who lost it. The old token and
/// its session stop working in the same transaction; the new one is shown once.
async fn reissue_token(
    State(state): State<AppState>,
    Participant(ctx): Participant<WRITE>,
    Path(bot_id): Path<String>,
    Bytes(body): Bytes,
) -> Result<Json<NewBotDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    require_human(&state, ctx.user_id).await?;
    let bot_id = UserId(parse_uuid(&bot_id)?);
    guard_over_bot(&state, ctx.user_id, bot_id).await?;
    let held = state.store.granted_base_permissions(bot_id).await?;
    let password = password_in_body(&body)?;
    require_password_for_admin_token(&state, ctx.user_id, held, password.as_deref()).await?;
    // Judged again in the turn: the password check is too slow to hold it through.
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_server(&judging, ctx.user_id).await?;
    require_not_timed_out(&judging, ctx.user_id).await?;
    guard_over_bot(&judging, ctx.user_id, bot_id).await?;
    if judging.store.granted_base_permissions(bot_id).await? != held {
        return Err(ApiError::Conflict("that bot's permissions just changed"));
    }
    let caller = (
        ctx.user_id,
        judging.store.base_permissions(ctx.user_id).await?,
    );
    match state.store.reissue_bot_token_in(turn, bot_id, caller).await {
        Ok(reissued) => {
            super::session_revocation::sessions_revoked(&state, bot_id, &reissued.revoked);
            let shown = NewBotDto::new(&state, reissued.bot, reissued.token).await;
            Ok(Json(shown))
        }
        Err(ReissueError::NotCovered) => Err(ApiError::Forbidden),
        Err(ReissueError::NoSuchBot) => Err(ApiError::NotFound("no such bot")),
        Err(ReissueError::Removed) => Err(ApiError::Conflict(
            "restore the bot before issuing it a token",
        )),
        Err(ReissueError::ReadBack { revoked, error }) => {
            super::session_revocation::sessions_revoked(&state, bot_id, &revoked);
            Err(error.into())
        }
        Err(ReissueError::Internal(err)) => Err(err.into()),
    }
}

async fn bots_role(state: &AppState) -> Option<RoleId> {
    let roles = state.store.list_roles().await.unwrap_or_default();
    roles.iter().find(|role| role.is_bots_role).map(|r| r.id)
}

/// Changes what a bot's managed role grants, and its rights beside it; see
/// `docs/decisions/0028-bot-accounts.md`.
async fn set_permissions(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(bot_id): Path<String>,
    Json(req): Json<SetBotPermissionsRequest>,
) -> Result<Json<BotDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    require_human(&state, ctx.user_id).await?;
    let bot_id = UserId(parse_uuid(&bot_id)?);

    let (ladder, current) = guard_over_bot(&state, ctx.user_id, bot_id).await?;
    // The same reach `PATCH /roles` needs; a role this creates starts at the bottom.
    ladder.reach_role(current.as_ref().map_or(0, |role| role.position))?;

    let caller_effective = state.store.base_permissions(ctx.user_id).await?;
    let permissions = grantable(caller_effective, req.permissions)?;
    require_password_for_admin_token(&state, ctx.user_id, permissions, req.password.as_deref())
        .await?;

    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_server(&judging, ctx.user_id).await?;
    let (ladder, current) = guard_over_bot(&judging, ctx.user_id, bot_id).await?;
    ladder.reach_role(current.as_ref().map_or(0, |role| role.position))?;
    let now_held = judging.store.base_permissions(ctx.user_id).await?;
    grantable(now_held, req.permissions)?;
    let rights = req.discord_rights.map(DiscordRights::from_iter);
    let caller = (ctx.user_id, now_held);
    match state
        .store
        .update_bot_permissions_in(turn, bot_id, caller, permissions, rights)
        .await
    {
        Ok(bot) => {
            let shown_on = match bot.role_id {
                Some(own) => Some(own),
                // Without a role of its own, what it may do shows on the one all bots share.
                None => bots_role(&state).await,
            };
            for role_id in current.iter().map(|r| r.id).chain(shown_on) {
                state.hub.publish(Event::RoleChanged {
                    role_id,
                    change: None,
                });
            }
            Ok(Json(bot_dto(&state, bot)))
        }
        Err(UpdateBotPermissionsError::NotCovered) => Err(ApiError::Forbidden),
        Err(UpdateBotPermissionsError::NoSuchBot) => Err(ApiError::NotFound("no such bot")),
        Err(UpdateBotPermissionsError::Internal(err)) => Err(err.into()),
    }
}

/// Moves a bot to another prefix, refusing one where a command it registered
/// is already answered by another live bot; see
/// `docs/decisions/0069-bot-prefix-assignment.md`.
async fn set_prefix(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(bot_id): Path<String>,
    Json(req): Json<SetBotPrefixRequest>,
) -> Result<Json<BotDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    require_human(&state, ctx.user_id).await?;
    let bot_id = UserId(parse_uuid(&bot_id)?);
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_server(&judging, ctx.user_id).await?;
    guard_over_bot(&judging, ctx.user_id, bot_id).await?;
    let prefix = req.prefix.trim();
    validate_bot_prefix(prefix).map_err(ApiError::BadRequest)?;

    match state.store.set_bot_prefix_in(turn, bot_id, prefix).await {
        Ok(()) => {}
        Err(SetBotPrefixError::NoSuchBot) => return Err(ApiError::NotFound("no such bot")),
        Err(SetBotPrefixError::Overlap(names)) => {
            return Err(ApiError::ConflictDetail(format!(
                "another bot already answers to {} under {prefix}",
                names.join(", ")
            )));
        }
        Err(SetBotPrefixError::Internal(err)) => return Err(err.into()),
    }
    let bot = state
        .store
        .list_bots(true)
        .await?
        .into_iter()
        .find(|bot| bot.user_id == bot_id)
        .ok_or(ApiError::NotFound("no such bot"))?;
    Ok(Json(bot_dto(&state, bot)))
}
