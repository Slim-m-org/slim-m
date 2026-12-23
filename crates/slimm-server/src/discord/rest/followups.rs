// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Further answers to an interaction, and changes to the ones given.

use axum::extract::Request;
use axum::http::StatusCode;
use axum::routing::{get, post};
use axum::{Json, Router};
use slimm_discord::error;
use slimm_discord::ids::Snowflake;
use slimm_discord::message::{Message, MessageBody};
use uuid::Uuid;

use super::caller::At;
use super::visit::Visit;
use crate::discord::Discord;
use crate::discord::compose::{Draft, Uploaded, change, draft, read};
use crate::discord::fault::{Answer, OrUnknown};
use crate::ids::MessageId;
use crate::ratelimit::Class;

/// The name of the first answer in place of its id.
const ORIGINAL: &str = "@original";

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/webhooks/{app}/{token}", post(send))
        .route(
            "/webhooks/{app}/{token}/messages/{message}",
            get(one).patch(edit).delete(delete),
        )
}

type Place = At<(Snowflake, String, String)>;

impl Visit {
    async fn read(&self, request: Request) -> Answer<(MessageBody, Vec<Uploaded>)> {
        let channel = self.interaction.channel_id;
        read(request, (&self.discord, &self.native), channel).await
    }

    async fn draft(&self, request: Request) -> Answer<Draft> {
        let (body, files) = self.read(request).await?;
        draft(&self.view, self.interaction.channel_id, body, files).await
    }

    /// The deferred answer whose message is still to come.
    async fn promise(&self) -> Answer<Option<(Uuid, bool)>> {
        let given = self
            .view
            .store()
            .discord_answer(self.interaction.id)
            .await?;
        let given = given.or_unknown(error::UNKNOWN_WEBHOOK)?;
        let promised = given.promised_id.filter(|_| given.original_id.is_none());
        Ok(promised.map(|id| (id, given.ephemeral)))
    }

    /// Whether the message is private was settled when it was promised.
    async fn keep(&self, promise: (Uuid, bool), mut draft: Draft) -> Answer<Json<Message>> {
        let (store, id) = (self.view.store(), self.interaction.id);
        let (promised, ephemeral) = promise;
        draft.ephemeral = ephemeral;
        let posted = self.answering().send(draft, Some(promised)).await?;
        store.set_discord_original(id, Some(posted.id)).await?;
        posted.shown.map(Json)
    }

    async fn find(&self, name: &str) -> Answer<MessageId> {
        if name == ORIGINAL {
            let given = self
                .view
                .store()
                .discord_answer(self.interaction.id)
                .await?;
            let original = given.and_then(|given| given.original_id);
            return original.or_unknown(error::UNKNOWN_MESSAGE);
        }
        let id = Snowflake::parse(name).or_unknown(error::UNKNOWN_MESSAGE)?;
        if let Some(held) = self.view.held_at(id).await? {
            return Ok(held);
        }
        let found = self.view.ids().find_message(id).await?;
        let found = found.or_unknown(error::UNKNOWN_MESSAGE)?;
        // The token is good for this interaction's own answers and the pressed message only.
        let extras = self.view.extras_of(found).await?;
        let answers = extras
            .interaction
            .is_some_and(|by| by.id == self.interaction.wire_id);
        match answers || self.interaction.message_id == Some(found) {
            true => Ok(found),
            false => Err(error::UNKNOWN_MESSAGE.into()),
        }
    }
}

async fn send(
    At(_): At<(Snowflake, String)>,
    visit: Visit,
    request: Request,
) -> Answer<Json<Message>> {
    let draft = visit.draft(request).await?;
    if let Some(promise) = visit.promise().await? {
        return visit.keep(promise, draft).await;
    }
    let posted = visit.answering().send(draft, None).await?;
    visit
        .view
        .store()
        .count_discord_followup(visit.interaction.id)
        .await?;
    posted.shown.map(Json)
}

async fn one(At((_, _, name)): Place, visit: Visit) -> Answer<Json<Message>> {
    visit.native.charge(&visit.discord, Class::AuthedRead)?;
    if name == ORIGINAL {
        return visit.original().await.map(Json);
    }
    let id = visit.find(&name).await?;
    visit.answering().read(id).await.map(Json)
}

async fn edit(At((_, _, name)): Place, visit: Visit, request: Request) -> Answer<Json<Message>> {
    if name == ORIGINAL
        && let Some(promise) = visit.promise().await?
    {
        return visit.keep(promise, visit.draft(request).await?).await;
    }
    let id = visit.find(&name).await?;
    let (body, files) = visit.read(request).await?;
    let place = (visit.interaction.channel_id, id);
    let draft = change(&visit.view, place, body, files).await?;
    visit.answering().edit(id, draft, false).await.map(Json)
}

async fn delete(At((_, _, name)): Place, visit: Visit) -> Answer<StatusCode> {
    let id = visit.find(&name).await?;
    visit.answering().delete(id).await?;
    if name == ORIGINAL {
        let store = visit.view.store();
        store
            .set_discord_original(visit.interaction.id, None)
            .await?;
    }
    Ok(StatusCode::NO_CONTENT)
}
