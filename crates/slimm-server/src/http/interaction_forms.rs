// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot answers a press by opening a small form, and the member's submission
//! reaches the bot as an interaction of its own. See
//! docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.

use std::sync::Arc;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::routing::post;
use serde::Deserialize;
use uuid::Uuid;

use super::AppState;
use super::error::ApiError;
use super::extract::{INTERACTION, Json, WRITE};
use super::form_choices::Asking;
use super::hidden_chars::is_hidden_char;
use super::interactions::{InteractionDto, answer, own_interaction, record_and_publish};
use super::interactions::{require_listening_bot, require_live_bot};
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::components::form::{self, Answers, Form};
use crate::hub::{BotReply, Event};
use crate::ids::{ChannelId, InteractionId};
use crate::permissions::Permissions;
use crate::store::{Interaction, InteractionInput, InteractionKind, SubmissionClaim, now_ms};

/// Room for menus with all their options; refused well before axum's 2 MB default.
const BODY_LIMIT: usize = 256 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels/{channelId}/interactions/{interactionId}/form",
            post(open),
        )
        .route(
            "/channels/{channelId}/interactions/{interactionId}/submit",
            post(submit),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

/// The bot opens a form for the member whose press it received. That answers
/// the press, so the member's button stops waiting.
async fn open(
    Participant(ctx): Participant<WRITE>,
    Path((channel_id, interaction_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(mut form): Json<Form>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let id = InteractionId(parse_uuid(&interaction_id)?);
    form::validate(&mut form, is_hidden_char).map_err(ApiError::BadRequest)?;
    let interaction = own_interaction(&state, ctx.user_id, channel_id, id).await?;
    if !state.store.set_interaction_form(id, &form).await? {
        // A retry of an open whose reply was lost finishes the job instead of failing.
        let same = state.store.interaction_form(id).await?.as_ref() == Some(&form);
        if !same {
            return Err(ApiError::Conflict("this press already opened a form"));
        }
        if interaction.answered {
            return Ok(StatusCode::NO_CONTENT);
        }
    }
    let asking = Asking {
        state: &state,
        person: interaction.clicker_id,
        bot: ctx.user_id,
        channel: channel_id,
    };
    asking.narrow(&mut form).await?;
    answer(&state, &interaction).await?;
    state
        .hub
        .publish(Event::BotReply(BotReply::InteractionForm {
            interaction: Arc::new(interaction),
            form: Arc::new(form),
        }));
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct SubmitRequest {
    /// Chosen by the client, so a retried submission is the same one.
    id: String,
    /// Texts and what was chosen in the other fields, by the field's `custom_id`.
    #[serde(flatten)]
    answers: Answers,
}

/// The member sends their answers to the form the bot opened for them. Any
/// refusal that depends on the press, the form or the bot is the same 404.
async fn submit(
    Participant(ctx): Participant<INTERACTION>,
    Path((channel_id, interaction_id)): Path<(String, String)>,
    State(state): State<AppState>,
    Json(req): Json<SubmitRequest>,
) -> Result<Json<InteractionDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let origin_id = InteractionId(parse_uuid(&interaction_id)?);
    let id = InteractionId(parse_uuid(&req.id)?);
    if !state
        .store
        .has_permission(ctx.user_id, channel_id, Permissions::VIEW_CHANNEL)
        .await?
        || state.store.is_bot(ctx.user_id).await?
    {
        return Err(ApiError::Forbidden);
    }
    const GONE: ApiError = ApiError::NotFound("form not found");
    let origin = state
        .store
        .interaction(origin_id)
        .await?
        .filter(|i| i.clicker_id == ctx.user_id && i.channel_id == channel_id)
        .ok_or(GONE)?;
    let form = state.store.interaction_form(origin_id).await?;
    let mut form = form.ok_or(GONE)?;
    require_live_bot(&state, origin.bot_id, channel_id).await?;
    require_listening_bot(&state, origin.bot_id, channel_id, (id, origin.message_id)).await?;
    let asking = Asking {
        state: &state,
        person: ctx.user_id,
        bot: origin.bot_id,
        channel: channel_id,
    };
    asking.narrow(&mut form).await?;
    let answers = form
        .check_answers(req.answers, is_hidden_char)
        .map_err(ApiError::BadRequest)?;
    let files = asking.look_up(&form, &answers).await?;
    let display_name = state
        .store
        .user_profile(ctx.user_id)
        .await?
        .ok_or(ApiError::Forbidden)?
        .display_name;
    let fresh = Interaction {
        id,
        bot_id: origin.bot_id,
        clicker_id: ctx.user_id,
        channel_id,
        message_id: origin.message_id,
        custom_id: form.custom_id,
        kind: InteractionKind::FormSubmit,
        option_id: None,
        created_at: now_ms(),
        wire_id: Uuid::now_v7(),
        answered: false,
        command_kind: None,
    };
    let given = asking.keep(&files, fresh.created_at).await?;
    match state
        .store
        .claim_form_submission(origin_id, id, &answers)
        .await?
    {
        SubmissionClaim::Taken => {
            return Err(ApiError::Conflict("this form was already submitted"));
        }
        SubmissionClaim::Fresh | SubmissionClaim::Replay => {}
    }
    // A retry of one that arrived gives the bot no more time.
    if state.store.interaction(id).await?.is_none() {
        let held = state.hub.form_files();
        given.into_iter().for_each(|file| held.hold(file));
    }
    let input = InteractionInput {
        answers,
        files,
        origin_id: Some(origin_id),
        ..InteractionInput::default()
    };
    record_and_publish(&state, fresh, display_name, input).await
}
