// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot answers a press by opening a small form, and the member's submission
//! reaches the bot as an interaction of its own. See
//! docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.

use std::collections::BTreeMap;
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
use super::hidden_chars::is_hidden_char;
use super::interactions::require_live_bot;
use super::interactions::{InteractionDto, answer, own_interaction, record_and_publish};
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::components::form::{self, Answers, FieldKind, Form, FormField};
use crate::hub::Event;
use crate::ids::{ChannelId, InteractionId, UserId};
use crate::permissions::Permissions;
use crate::store::{Interaction, InteractionInput, InteractionKind, SubmissionClaim, now_ms};

/// Both bodies are a few short fields; refused well before axum's 2 MB default.
const BODY_LIMIT: usize = 64 * 1024;

/// The bot can still ask in another way, so it is told apart from a form that is wrong.
pub(crate) const FORM_NEEDS_NEWER_APP: &str = "form_needs_newer_app";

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
    if form.needs_rich_app() && !interaction.rich_forms {
        return Err(ApiError::Coded {
            status: StatusCode::CONFLICT,
            message: "this member's app can only show text fields in a form",
            code: FORM_NEEDS_NEWER_APP,
        });
    }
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
    answer(&state, &interaction).await?;
    state.hub.publish(Event::InteractionForm {
        interaction: Arc::new(interaction),
        form: Arc::new(form),
    });
    Ok(StatusCode::NO_CONTENT)
}

/// Whether `id` names what `field` asks for, and `person` may know of it.
async fn can_be_picked(
    state: &AppState,
    person: UserId,
    field: &FormField,
    id: &str,
) -> Result<bool, ApiError> {
    let store = &state.store;
    let id = parse_uuid(id)?;
    let kind = field.kind;
    if matches!(kind, FieldKind::Person | FieldKind::PersonOrRole)
        && store.is_member(UserId(id)).await?
    {
        return Ok(true);
    }
    if matches!(kind, FieldKind::Role | FieldKind::PersonOrRole) {
        let roles = store.list_roles().await?;
        return Ok(roles.iter().any(|role| role.id.0 == id));
    }
    let channel = ChannelId(id);
    let sees = Permissions::VIEW_CHANNEL;
    if kind != FieldKind::Channel || !store.has_permission(person, channel, sees).await? {
        return Ok(false);
    }
    let kinds = &field.channel_kinds;
    let found = store.channel(channel).await?;
    Ok(found.is_some_and(|found| kinds.is_empty() || kinds.contains(&found.kind)))
}

#[derive(Deserialize)]
struct SubmitRequest {
    /// Chosen by the client, so a retried submission is the same one.
    id: String,
    #[serde(default)]
    fields: BTreeMap<String, String>,
    /// What was chosen in the fields that are not typed in, by their `custom_id`.
    #[serde(default)]
    choices: BTreeMap<String, Vec<String>>,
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
    let form = state.store.interaction_form(origin_id).await?.ok_or(GONE)?;
    require_live_bot(&state, origin.bot_id, channel_id).await?;
    let given = Answers {
        fields: req.fields,
        choices: req.choices,
    };
    let answers = form
        .check_answers(given, is_hidden_char)
        .map_err(ApiError::BadRequest)?;
    for field in form.fields.iter().filter(|field| field.kind.is_picked()) {
        let picked = answers.choices.get(&field.custom_id);
        for id in picked.into_iter().flatten() {
            if !can_be_picked(&state, ctx.user_id, field, id).await? {
                return Err(ApiError::BadRequest(
                    "a choice is not one this field offers",
                ));
            }
        }
    }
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
        rich_forms: false,
        command_kind: None,
    };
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
    let input = InteractionInput {
        fields: answers.fields,
        choices: answers.choices,
        origin_id: Some(origin_id),
        ..InteractionInput::default()
    };
    record_and_publish(&state, fresh, display_name, input).await
}
