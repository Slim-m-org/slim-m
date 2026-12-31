// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deployment-wide settings, read and written by an administrator.
//!
//! Reading is gated the same as writing rather than being open to any member.
//! Whether a Space is open to join is already public through `/version`, which
//! onboarding needs before an account exists; this route exists so the one
//! screen that can change it can also show what it is now, and gating both on
//! the same bit means nothing else about a deployment's configuration becomes
//! member-readable when a second setting lands here.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::require_manage_server;
use super::extract::{Authed, AuthedLimited, Json, WRITE, enforce};
use super::hidden_chars::{draws_nothing, is_hidden_char};
use super::messages::parse_uuid;
use crate::hub::Event;
use crate::ids::{ChannelId, UserId};
use crate::logging::LogMode;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{
    DEFAULT_WELCOME_MESSAGE, JoinPolicy, MAX_SPACE_DESCRIPTION_CHARS, MAX_SPACE_NAME_CHARS,
    MAX_TRANSCRIPT_RETENTION_DAYS, MAX_WELCOME_MESSAGE_CHARS, NEW_ACCOUNT_LIMIT_CHOICES,
    SpaceSettingsPatch, SpaceWelcome, TotpPolicy, TranscriptionMode,
};

const BODY_LIMIT: usize = 4 * 1024;

/// The Space settings routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/settings", get(read).patch(update))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct SpaceSettingsDto {
    /// The Space's name, shown in the channel list header and on invites.
    name: String,
    join_policy: String,
    /// `off`, `optional` or `required_for_elevated`; see
    /// [`crate::store::TotpPolicy`].
    #[serde(skip_serializing_if = "Option::is_none")]
    totp_policy: Option<String>,
    /// Shown on the invite landing card; empty means none.
    description: String,
    /// When the banner was last set, or null for none.
    banner_updated_at: Option<i64>,
    /// When the icon was last set, or null for none.
    icon_updated_at: Option<i64>,
    /// What "Space default" means for members' noise suppression.
    strong_noise_suppression: bool,
    /// Whether clips can be played into calls.
    soundboard_enabled: bool,
    /// Whether hands can be raised in calls.
    raised_hands_enabled: bool,
    /// Whether every member may create invites, not only holders of CREATE_INVITE.
    members_can_invite: bool,
    /// Whether invites that allow it may create passwordless trial accounts.
    trial_accounts: bool,
    /// Whether the member list leaves bots out, for everyone.
    hide_bots_in_member_list: bool,
    /// Whether module badges show beside names in the member list, for everyone.
    module_member_badges: bool,
    /// Whether module sections show on profile cards, for everyone.
    module_profile_sections: bool,
    /// Whether a welcome message is posted when someone joins.
    welcome_enabled: bool,
    /// Where the welcome is posted, or null for none.
    welcome_channel_id: Option<String>,
    /// The welcome template; `{user}` and `{space}` are filled in.
    welcome_message: String,
    /// What an empty `welcome_message` posts, so the client never keeps its own copy.
    welcome_default_message: &'static str,
    /// Whether the server transcribes calls: `off`, `on_request` or `always`.
    call_transcription: &'static str,
    /// Days a finished call transcript is kept, or null to keep it forever.
    call_transcript_retention_days: Option<i64>,
    /// False when the call audio listener is not configured, so transcription cannot be turned on.
    call_transcription_available: bool,
    /// False when whoever runs the server has not allowed link previews, so they cannot be turned on.
    link_previews_allowed: bool,
    /// Whether the server turns voice messages into text.
    transcribe_voice_messages: bool,
    /// False when the speech listener is not configured, so voice transcripts cannot be turned on.
    transcribe_voice_messages_available: bool,
    /// How much the server logs: `off`, `compact` or `verbose` (decision 0129).
    debug_logging: &'static str,
    /// Whether a transcribed call acts on its wake phrase, such as "hey space, mark that".
    voice_commands: bool,
    voice_command_phrase: String,
    /// How long a new account is limited, in seconds; 0 is off.
    new_account_limit_seconds: i64,
    /// Whether nothing was chosen, so the limit above follows the join policy.
    new_account_limit_automatic: bool,
}

/// The PATCH body: only the fields present are written.
#[derive(Deserialize)]
struct UpdateSpaceSettingsDto {
    name: Option<String>,
    join_policy: Option<String>,
    totp_policy: Option<String>,
    description: Option<String>,
    strong_noise_suppression: Option<bool>,
    soundboard_enabled: Option<bool>,
    raised_hands_enabled: Option<bool>,
    members_can_invite: Option<bool>,
    trial_accounts: Option<bool>,
    hide_bots_in_member_list: Option<bool>,
    module_member_badges: Option<bool>,
    module_profile_sections: Option<bool>,
    welcome_enabled: Option<bool>,
    /// An empty string clears the channel.
    welcome_channel_id: Option<String>,
    welcome_message: Option<String>,
    call_transcription: Option<String>,
    /// Absent leaves it alone; null keeps transcripts forever.
    #[serde(default, deserialize_with = "present")]
    call_transcript_retention_days: Option<Option<i64>>,
    transcribe_voice_messages: Option<bool>,
    debug_logging: Option<String>,
    voice_commands: Option<bool>,
    voice_command_phrase: Option<String>,
    /// Null goes back to automatic.
    #[serde(default, deserialize_with = "present")]
    new_account_limit_seconds: Option<Option<i64>>,
}

/// Tells a null field from an absent one, which `#[serde(default)]` leaves as `None`.
pub(super) fn present<'de, D, T>(deserializer: D) -> Result<Option<Option<T>>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::<T>::deserialize(deserializer).map(Some)
}

/// Parses the two transcript settings before anything is written. Turning transcription on
/// needs the listener, so a Space without one refuses rather than offering what cannot run.
fn transcript_settings(
    state: &AppState,
    body: &UpdateSpaceSettingsDto,
) -> Result<(Option<TranscriptionMode>, Option<Option<i64>>), ApiError> {
    let mode = match body.call_transcription.as_deref() {
        None => None,
        Some(raw) => {
            let mode = TranscriptionMode::parse(raw).ok_or(ApiError::BadRequest(
                "call_transcription must be off, on_request or always",
            ))?;
            if mode != TranscriptionMode::Off && !state.call_audio.is_enabled() {
                return Err(ApiError::Conflict(
                    "call transcription needs the call audio listener, which this server does not have",
                ));
            }
            Some(mode)
        }
    };
    if let Some(Some(days)) = body.call_transcript_retention_days
        && !(1..=MAX_TRANSCRIPT_RETENTION_DAYS).contains(&days)
    {
        return Err(ApiError::BadRequest(
            "call_transcript_retention_days must be between 1 and 3650, or null",
        ));
    }
    Ok((mode, body.call_transcript_retention_days))
}

async fn dto(state: &AppState) -> Result<SpaceSettingsDto, ApiError> {
    let landing = state.store.space_landing().await?;
    let welcome = state.store.space_welcome().await?;
    let display = state.store.module_display().await?;
    let commands = state.store.voice_commands().await?;
    Ok(SpaceSettingsDto {
        name: state.store.deployment_name().await?,
        join_policy: state.store.join_policy().await?.as_str().to_owned(),
        totp_policy: Some(state.store.totp_policy().await?.as_str().to_owned()),
        description: landing.description,
        banner_updated_at: landing.banner_updated_at,
        icon_updated_at: landing.icon_updated_at,
        strong_noise_suppression: state.store.strong_noise_suppression().await?,
        soundboard_enabled: state.store.soundboard_enabled().await?,
        raised_hands_enabled: state.store.raised_hands_enabled().await?,
        members_can_invite: state.store.members_can_invite().await?,
        trial_accounts: state.store.trial_accounts_enabled().await?,
        hide_bots_in_member_list: state.store.hide_bots_in_member_list().await?,
        module_member_badges: display.member_badges,
        module_profile_sections: display.profile_sections,
        welcome_enabled: welcome.enabled,
        welcome_channel_id: welcome.channel_id.map(|id| id.to_string()),
        welcome_message: welcome.message,
        welcome_default_message: DEFAULT_WELCOME_MESSAGE,
        call_transcription: state.store.call_transcription().await?.as_str(),
        call_transcript_retention_days: state.store.call_transcript_retention_days().await?,
        call_transcription_available: state.call_audio.is_enabled(),
        link_previews_allowed: state.link_previews.is_allowed(),
        transcribe_voice_messages: state.store.transcribe_voice_messages().await?,
        transcribe_voice_messages_available: state.call_audio.is_enabled(),
        debug_logging: state.store.log_mode().await?.as_str(),
        voice_commands: commands.on,
        voice_command_phrase: commands.phrase,
        new_account_limit_seconds: state.store.new_account_limit_seconds().await?,
        new_account_limit_automatic: state.store.new_account_limit_is_automatic().await?,
    })
}

fn validate_description(raw: &str) -> Result<&str, ApiError> {
    let trimmed = raw.trim();
    if trimmed.chars().count() > MAX_SPACE_DESCRIPTION_CHARS {
        return Err(ApiError::BadRequest(
            "description must be 280 characters or fewer",
        ));
    }
    if trimmed.chars().any(is_hidden_char) {
        return Err(ApiError::BadRequest(
            "description must not contain control or invisible characters",
        ));
    }
    Ok(trimmed)
}

pub(crate) fn validate_name(raw: &str) -> Result<&str, ApiError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(ApiError::BadRequest("name must not be empty"));
    }
    if trimmed.chars().count() > MAX_SPACE_NAME_CHARS {
        return Err(ApiError::BadRequest("name must be 64 characters or fewer"));
    }
    if trimmed.chars().any(is_hidden_char) {
        return Err(ApiError::BadRequest(
            "name must not contain control or invisible characters",
        ));
    }
    if draws_nothing(trimmed) {
        return Err(ApiError::BadRequest("name must not be blank"));
    }
    Ok(trimmed)
}

/// The welcome settings after this PATCH, or `None` when it names none of them.
/// Turning it on needs a text channel; an empty message posts the default.
async fn merged_welcome(
    state: &AppState,
    caller: UserId,
    body: &UpdateSpaceSettingsDto,
) -> Result<Option<SpaceWelcome>, ApiError> {
    if body.welcome_enabled.is_none()
        && body.welcome_channel_id.is_none()
        && body.welcome_message.is_none()
    {
        return Ok(None);
    }
    let mut welcome = state.store.space_welcome().await?;
    let stored_channel = welcome.channel_id;
    if let Some(enabled) = body.welcome_enabled {
        welcome.enabled = enabled;
    }
    if let Some(raw) = body.welcome_channel_id.as_deref().map(str::trim) {
        welcome.channel_id = match raw {
            "" => None,
            raw => {
                let id = ChannelId(parse_uuid(raw)?);
                Some(id)
            }
        };
    }
    if let Some(raw) = body.welcome_message.as_deref() {
        welcome.message = validate_welcome_message(raw)?.to_owned();
    }
    if let Some(id) = welcome.channel_id
        && (welcome.enabled || Some(id) != stored_channel)
    {
        welcome_channel(state, caller, id).await?;
    }
    if welcome.enabled && welcome.channel_id.is_none() {
        return Err(ApiError::BadRequest(
            "a welcome needs a channel before it can be turned on",
        ));
    }
    Ok(Some(welcome))
}

/// Refuses the welcome channel unless it is a text channel, not a thread, that
/// `caller` could post in: the welcome carries their words, so one they cannot see answers as missing.
async fn welcome_channel(state: &AppState, caller: UserId, id: ChannelId) -> Result<(), ApiError> {
    let held = state.store.permissions_in_channel(caller, id).await?;
    let channel = state.store.channel(id).await?;
    let is_text = channel.is_some_and(|c| c.kind == "text" && !c.is_thread());
    if !is_text || !held.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::BadRequest(
            "welcome_channel_id must be a text channel",
        ));
    }
    match held.contains(Permissions::SEND_MESSAGES) {
        true => Ok(()),
        false => Err(ApiError::Forbidden),
    }
}

fn validate_welcome_message(raw: &str) -> Result<&str, ApiError> {
    let trimmed = raw.trim();
    if trimmed.chars().count() > MAX_WELCOME_MESSAGE_CHARS {
        return Err(ApiError::BadRequest(
            "welcome_message must be 500 characters or fewer",
        ));
    }
    if trimmed.chars().any(|c| c != '\n' && is_hidden_char(c)) {
        return Err(ApiError::BadRequest(
            "welcome_message must not contain control or invisible characters",
        ));
    }
    Ok(trimmed)
}

async fn read(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<SpaceSettingsDto>, ApiError> {
    // AuthedRead, not Write: this reads one config value, same as `update` writes one.
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_manage_server(&state, ctx.user_id).await?;
    Ok(Json(dto(&state).await?))
}

/// Turning the switch off ends the invites members already made, and says so in the audit log.
async fn revoke_member_invites(
    state: &AppState,
    actor: crate::ids::UserId,
) -> Result<(), ApiError> {
    let revoked = state.store.revoke_invites_without_rights().await?;
    if revoked > 0 {
        let detail = serde_json::json!({ "count": revoked }).to_string();
        state
            .store
            .record_admin_change(actor, "invite.revoke_members", None, &detail)
            .await?;
    }
    Ok(())
}

/// Refuses a change to the two-factor policy from an administrator who has no factor of their own.
async fn require_own_factor_to_change_policy(
    state: &AppState,
    actor: crate::ids::UserId,
    requested: TotpPolicy,
) -> Result<(), ApiError> {
    if state.store.totp_policy().await? == requested || state.store.is_bot(actor).await? {
        return Ok(());
    }
    if state.store.totp_status(actor).await?.enabled {
        return Ok(());
    }
    Err(ApiError::ForbiddenBecause(POLICY_NEEDS_OWN_FACTOR))
}

/// Refuses with a reason of its own, so a client can tell it from a missing permission.
pub(crate) const POLICY_NEEDS_OWN_FACTOR: &str =
    "turn on two-factor sign-in on your own account before changing the two-factor policy";

/// An unrecognised policy is refused rather than coerced, so a typo cannot
/// silently leave a Space on whichever branch the parser defaults to.
async fn update(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Json(body): Json<UpdateSpaceSettingsDto>,
) -> Result<Json<SpaceSettingsDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;

    if body.name.is_none()
        && body.join_policy.is_none()
        && body.totp_policy.is_none()
        && body.description.is_none()
        && body.strong_noise_suppression.is_none()
        && body.soundboard_enabled.is_none()
        && body.raised_hands_enabled.is_none()
        && body.members_can_invite.is_none()
        && body.trial_accounts.is_none()
        && body.hide_bots_in_member_list.is_none()
        && body.module_member_badges.is_none()
        && body.module_profile_sections.is_none()
        && body.welcome_enabled.is_none()
        && body.welcome_channel_id.is_none()
        && body.welcome_message.is_none()
        && body.call_transcription.is_none()
        && body.call_transcript_retention_days.is_none()
        && body.transcribe_voice_messages.is_none()
        && body.debug_logging.is_none()
        && body.voice_commands.is_none()
        && body.voice_command_phrase.is_none()
        && body.new_account_limit_seconds.is_none()
    {
        return Err(ApiError::BadRequest(
            "send name, join_policy, totp_policy, description, strong_noise_suppression, soundboard_enabled, raised_hands_enabled, members_can_invite, trial_accounts, hide_bots_in_member_list, a module display switch, a welcome field, a call transcript setting, transcribe_voice_messages, debug_logging, new_account_limit_seconds or a voice command setting",
        ));
    }
    if body.transcribe_voice_messages == Some(true) && !state.call_audio.is_enabled() {
        return Err(ApiError::Conflict(
            "voice message transcripts need the speech listener, which this server does not have",
        ));
    }
    if body
        .new_account_limit_seconds
        .flatten()
        .is_some_and(|s| !NEW_ACCOUNT_LIMIT_CHOICES.contains(&s))
    {
        return Err(ApiError::BadRequest(
            "new_account_limit_seconds must be 0, 3600, 86400, 259200 or 604800",
        ));
    }
    let log_mode = match body.debug_logging.as_deref() {
        Some(raw) => Some(LogMode::parse(raw).ok_or(ApiError::BadRequest(
            "debug_logging must be off, compact or verbose",
        ))?),
        None => None,
    };
    let welcome = merged_welcome(&state, ctx.user_id, &body).await?;
    let (transcription, retention) = transcript_settings(&state, &body)?;
    let commands = super::space_voice_commands::check(
        &state,
        body.voice_commands,
        body.voice_command_phrase.as_deref(),
        transcription,
    )
    .await?;
    let name = body.name.as_deref().map(validate_name).transpose()?;
    let changes_version = name.is_some()
        || body.description.is_some()
        || body.strong_noise_suppression.is_some()
        || body.soundboard_enabled.is_some()
        || body.raised_hands_enabled.is_some()
        || body.members_can_invite.is_some()
        || body.trial_accounts.is_some()
        || body.new_account_limit_seconds.is_some()
        || body.hide_bots_in_member_list.is_some()
        || body.module_member_badges.is_some()
        || body.module_profile_sections.is_some()
        || body.transcribe_voice_messages.is_some()
        || transcription.is_some()
        || log_mode.is_some();
    let description = body
        .description
        .as_deref()
        .map(validate_description)
        .transpose()?;
    let join = match body.join_policy.as_deref() {
        Some("invite") => Some(JoinPolicy::Invite),
        Some("open") => Some(JoinPolicy::Open),
        Some(_) => return Err(ApiError::BadRequest("join_policy must be invite or open")),
        None => None,
    };
    // Parsed before either write, so a bad value cannot leave the join policy changed and the request refused.
    let totp = match body.totp_policy.as_deref() {
        Some(value) => Some(TotpPolicy::parse(value).ok_or(ApiError::BadRequest(
            "totp_policy must be off, optional or required_for_elevated",
        ))?),
        None => None,
    };
    if let Some(totp) = totp {
        require_own_factor_to_change_policy(&state, ctx.user_id, totp).await?;
    }
    let _changing = match log_mode {
        Some(_) => Some(crate::logging::mode_change().await),
        None => None,
    };
    let patch = SpaceSettingsPatch {
        name,
        join_policy: join.map(JoinPolicy::as_str),
        totp_policy: totp.map(TotpPolicy::as_str),
        description,
        strong_noise_suppression: body.strong_noise_suppression,
        soundboard_enabled: body.soundboard_enabled,
        raised_hands_enabled: body.raised_hands_enabled,
        members_can_invite: body.members_can_invite,
        trial_accounts: body.trial_accounts,
        hide_bots_in_member_list: body.hide_bots_in_member_list,
        module_member_badges: body.module_member_badges,
        module_profile_sections: body.module_profile_sections,
        call_transcription: transcription.map(TranscriptionMode::as_str),
        call_transcript_retention_days: retention,
        transcribe_voice_messages: body.transcribe_voice_messages,
        voice_commands: commands.as_ref().and_then(|c| c.on),
        voice_command_phrase: commands.as_ref().and_then(|c| c.phrase.as_deref()),
        log_mode: log_mode.map(LogMode::as_str),
        welcome: welcome.as_ref(),
        new_account_limit_seconds: body.new_account_limit_seconds,
    };
    state.store.apply_space_settings(&patch).await?;
    if let Some(mode) = log_mode {
        crate::logging::apply_mode(mode);
    }
    // Everything above that `/version` shows, so every member's client re-reads it.
    if changes_version {
        state.hub.publish(Event::SpaceSettingsChanged);
    }
    if body.raised_hands_enabled == Some(false) {
        super::voice::voice_hands::lower_everywhere(&state).await;
    }
    if body.members_can_invite == Some(false) {
        revoke_member_invites(&state, ctx.user_id).await?;
    }
    Ok(Json(dto(&state).await?))
}
