// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The first answer to an interaction.

use std::collections::HashMap;

use axum::extract::Request;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use axum::{Json, Router};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::interaction::{Callback, Modal, Suggestions, reply};
use slimm_discord::message::{FLAG_EPHEMERAL, Message, MessageBody};
use uuid::Uuid;

use super::caller::{Ask, At, switch};
use super::visit::Visit;
use crate::discord::Discord;
use crate::discord::compose::{Uploaded, change, draft, native_names, read};
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::interactions::answer::Answering;
use crate::discord::interactions::{modal, number, wire_kind};
use crate::discord::view::View;
use crate::http::FORM_NEEDS_NEWER_APP;
use crate::http::ws::bridge::type_in;
use crate::ids::MessageId;

/// The flag of a message that only says an answer is on its way.
const FLAG_LOADING: i64 = 1 << 7;
const CHOICES_MAX: usize = 25;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/interactions/{interaction}/{token}/callback", post(answer))
}

#[derive(Deserialize)]
struct Wish {
    #[serde(default, deserialize_with = "switch")]
    with_response: bool,
}

/// What an answer did, for a library that asked to be told.
struct Done {
    message: Option<(Message, MessageId)>,
}

async fn answer(
    At((id, _)): At<(Snowflake, String)>,
    Ask(wish): Ask<Wish>,
    visit: Visit,
    request: Request,
) -> Answer<Response> {
    let interaction = &visit.interaction;
    let view = &visit.view;
    if number(interaction.wire_id) != id {
        return Err(error::UNKNOWN_INTERACTION.into());
    }
    let (callback, files) = read::<Callback>(
        request,
        (&visit.discord, &visit.native),
        interaction.channel_id,
    )
    .await?;
    let kind = callback.kind;
    if visit.is_question() {
        return suggest(&visit, callback).map(IntoResponse::into_response);
    }
    let ephemeral = data::<Flags>(&callback)?.flags & FLAG_EPHEMERAL != 0;
    let store = view.store();
    if !store
        .claim_discord_answer(interaction.id, kind, ephemeral)
        .await?
    {
        return Err(error::ALREADY_ACKNOWLEDGED.into());
    }
    let done = match first(&visit, callback, files).await {
        Ok(done) => done,
        Err(refused) => {
            store.release_discord_answer(interaction.id).await?;
            return Err(refused);
        }
    };
    if !wish.with_response {
        return Ok(StatusCode::NO_CONTENT.into_response());
    }
    let mut said = json!({
        "interaction": {
            "id": id,
            "type": wire_kind(interaction.kind),
            "response_message_id": done.message.as_ref().map(|(message, _)| message.id),
            "response_message_loading": kind == reply::DEFERRED_MESSAGE,
            "response_message_ephemeral": ephemeral,
        },
    });
    // Discord leaves out what an answer has not got.
    if let Some(interaction) = said["interaction"].as_object_mut() {
        interaction.retain(|_, value| !value.is_null());
    }
    if let (Some((message, _)), reply::MESSAGE | reply::UPDATE) = (done.message, kind) {
        said["resource"] = json!({"type": kind, "message": message});
    }
    Ok(Json(said).into_response())
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Flags {
    flags: i64,
}

fn data<T: DeserializeOwned + Default>(callback: &Callback) -> Answer<T> {
    let Some(data) = callback.data.clone().filter(|data| !data.is_null()) else {
        return Ok(T::default());
    };
    serde_json::from_value(data)
        .map_err(|wrong| FieldErrors::one("data", "BASE_TYPE_BAD_TYPE", wrong.to_string()).into())
}

async fn first(visit: &Visit, callback: Callback, files: Vec<Uploaded>) -> Answer<Done> {
    let answering = visit.answering();
    let (view, interaction) = (&visit.view, &visit.interaction);
    let store = view.store();
    let pressed = || interaction.message_id.or_unknown(error::UNKNOWN_MESSAGE);
    match callback.kind {
        reply::MESSAGE => {
            let body: MessageBody = data(&callback)?;
            let draft = draft(view, interaction.channel_id, body, files).await?;
            let posted = answering.send(draft, None).await?;
            // Before anything else can fail: this is what keeps the claim from being given back.
            let id = posted.id;
            store.set_discord_original(interaction.id, Some(id)).await?;
            Ok(Done {
                message: Some((posted.shown?, id)),
            })
        }
        reply::DEFERRED_MESSAGE => {
            let Flags { flags } = data(&callback)?;
            let ephemeral = flags & FLAG_EPHEMERAL != 0;
            let promised = Uuid::now_v7();
            store
                .promise_discord_original(interaction.id, promised)
                .await?;
            answering.acknowledge().await?;
            if !ephemeral {
                let app = &visit.discord.app;
                type_in(app, visit.native.ctx(), interaction.channel_id.0).await;
            }
            let loading = visit.loading(MessageId(promised), ephemeral).await?;
            Ok(Done {
                message: Some((loading, MessageId(promised))),
            })
        }
        reply::DEFERRED_UPDATE => {
            store
                .set_discord_original(interaction.id, Some(pressed()?))
                .await?;
            answering.acknowledge().await?;
            Ok(Done { message: None })
        }
        reply::UPDATE => {
            let id = pressed()?;
            let body: MessageBody = data(&callback)?;
            let draft = change(view, (interaction.channel_id, id), body, files).await?;
            let message = answering.edit(id, draft, true).await?;
            store.set_discord_original(interaction.id, Some(id)).await?;
            // An update that names no controls went through routes that know nothing of the press.
            answering.acknowledge().await?;
            Ok(Done {
                message: Some((message, id)),
            })
        }
        reply::MODAL => open(answering, &callback).await,
        _ => Err(wrong_kind()),
    }
}

fn wrong_kind() -> Fault {
    let said = "This interaction cannot be answered with that type.";
    FieldErrors::one("type", "BASE_TYPE_CHOICES", said).into()
}

async fn open(answering: Answering<'_>, callback: &Callback) -> Answer<Done> {
    use slimm_discord::interaction::MODAL_SUBMIT;
    let interaction = answering.interaction;
    if wire_kind(interaction.kind) == Some(MODAL_SUBMIT) {
        return Err(wrong_kind());
    }
    let modal = data::<Modal>(callback)?;
    let view = answering.bot.view;
    let form = modal::form(&modal, &known(view, &modal).await?)?;
    let sent = callback
        .data
        .as_ref()
        .map(Value::to_string)
        .unwrap_or_default();
    let store = answering.bot.view.store();
    store.set_discord_modal(interaction.id, &sent).await?;
    let path = format!(
        "/channels/{}/interactions/{}/form",
        interaction.channel_id, interaction.id
    );
    let opened = answering
        .bot
        .native
        .done(axum::http::Method::POST, &path, Some(&form))
        .await;
    if let Err(refused) = &opened
        && refused.code.as_deref() == Some(FORM_NEEDS_NEWER_APP)
    {
        let said = "The app of this person only shows text inputs in a modal.";
        return Err(FieldErrors::one("data.components", "COMPONENT_TYPE_INVALID", said).into());
    }
    opened.or_unknown(error::UNKNOWN_INTERACTION)?;
    Ok(Done { message: None })
}

/// Looks up whom the texts of `modal` name, and what it has chosen already.
async fn known(view: &View, modal: &Modal) -> anyhow::Result<modal::Known> {
    let ids = view.ids();
    let mut picked = HashMap::new();
    for (kind, id) in modal::presets(modal) {
        let found = match kind.as_str() {
            "user" => ids.find_user(id).await?.map(|user| user.to_string()),
            "role" => ids.find_role(id).await?.map(|role| role.to_string()),
            "channel" => ids.find_channel(id).await?.map(|one| one.to_string()),
            _ => None,
        };
        picked.extend(found.map(|found| (id, found)));
    }
    Ok(modal::Known {
        names: native_names(view, &modal::texts(modal)).await?,
        picked,
    })
}

fn suggest(visit: &Visit, callback: Callback) -> Answer<StatusCode> {
    if callback.kind != reply::AUTOCOMPLETE {
        return Err(wrong_kind());
    }
    let Suggestions { choices } = data(&callback)?;
    if choices.len() > CHOICES_MAX {
        let said = "Must be 25 or fewer in length.";
        return Err(FieldErrors::one("data.choices", "BASE_TYPE_MAX_LENGTH", said).into());
    }
    let suggestions = visit.discord.app.hub.suggestions();
    match suggestions.answer(visit.interaction.id, choices) {
        true => Ok(StatusCode::NO_CONTENT),
        false => Err(error::UNKNOWN_INTERACTION.into()),
    }
}

impl Visit {
    /// What stands in the place of a promised answer, as Discord shows one.
    async fn loading(&self, id: MessageId, ephemeral: bool) -> Answer<Message> {
        let view = &self.view;
        let private = if ephemeral { FLAG_EPHEMERAL } else { 0 };
        Ok(Message {
            id: view.ids().message(id).await?,
            channel_id: view.ids().channel(self.interaction.channel_id).await?,
            author: view.user_or_gone(view.bot()).await?,
            timestamp: slimm_discord::time::iso(crate::store::now_ms()),
            flags: FLAG_LOADING | private,
            kind: 20,
            ..Message::default()
        })
    }

    /// The first answer: the message itself, or the promise of it.
    pub(super) async fn original(&self) -> Answer<Message> {
        let store = self.view.store();
        let given = store.discord_answer(self.interaction.id).await?;
        let given = given.or_unknown(error::UNKNOWN_MESSAGE)?;
        match (given.original_id, given.promised_id) {
            (Some(id), _) => self.answering().read(id).await,
            (None, Some(id)) => self.loading(MessageId(id), given.ephemeral).await,
            (None, None) => Err(error::UNKNOWN_MESSAGE.into()),
        }
    }
}
