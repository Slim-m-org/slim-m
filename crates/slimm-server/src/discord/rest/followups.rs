// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Further answers to an interaction, and changes to the ones given. Webhooks share the
//! addresses; what holds the token says which of the two is meant.

use axum::extract::Request;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use slimm_discord::error;
use slimm_discord::ids::Snowflake;
use slimm_discord::message::{Message, MessageBody};
use uuid::Uuid;

use super::caller::{Ask, At};
use super::hook::Holder;
use super::hook_posts::Asked;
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

    /// Whether the answer is deferred and its message still to come.
    async fn is_promised(&self) -> Answer<bool> {
        let given = self
            .view
            .store()
            .discord_answer(self.interaction.id)
            .await?;
        let given = given.or_unknown(error::UNKNOWN_WEBHOOK)?;
        Ok(given.promised_id.is_some())
    }

    /// The deferred answer whose message is still to come, which is now the caller's alone.
    async fn take_promise(&self) -> Answer<Option<(Uuid, bool)>> {
        let (store, id) = (self.view.store(), self.interaction.id);
        let given = store.discord_answer(id).await?;
        given.or_unknown(error::UNKNOWN_WEBHOOK)?;
        Ok(store.take_discord_promise(id).await?)
    }

    /// Whether the message is private was settled when it was promised.
    async fn keep(&self, promise: (Uuid, bool), mut draft: Draft) -> Answer<Json<Message>> {
        let (store, id) = (self.view.store(), self.interaction.id);
        let (promised, ephemeral) = promise;
        draft.ephemeral = ephemeral;
        let posted = match self.answering().send(draft, Some(promised)).await {
            Ok(posted) => posted,
            Err(refused) => {
                store.promise_discord_original(id, promised).await?;
                return Err(refused);
            }
        };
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
    Ask(asked): Ask<Asked>,
    holder: Holder,
    request: Request,
) -> Answer<Response> {
    match holder {
        Holder::Visit(visit) => Ok(answer(&visit, request).await?.into_response()),
        Holder::Hook(hook) => hook.post(asked, request).await,
        Holder::Plain(hook) => hook.post(asked, request).await,
    }
}

async fn answer(visit: &Visit, request: Request) -> Answer<Json<Message>> {
    let draft = visit.draft(request).await?;
    if let Some(promise) = visit.take_promise().await? {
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

async fn one(
    At((_, _, name)): Place,
    Ask(asked): Ask<Asked>,
    holder: Holder,
) -> Answer<Json<Message>> {
    let visit = match holder {
        Holder::Visit(visit) => visit,
        other => return other.hook()?.read(asked, &name).await.map(Json),
    };
    visit.native.charge(&visit.discord, Class::AuthedRead)?;
    if name == ORIGINAL {
        return visit.original().await.map(Json);
    }
    let id = visit.find(&name).await?;
    visit.answering().read(id).await.map(Json)
}

async fn edit(
    At((_, _, name)): Place,
    Ask(asked): Ask<Asked>,
    holder: Holder,
    request: Request,
) -> Answer<Json<Message>> {
    let visit = match holder {
        Holder::Visit(visit) => visit,
        other => return other.hook()?.edit(asked, &name, request).await.map(Json),
    };
    if name == ORIGINAL && visit.is_promised().await? {
        // Read first: what is refused here must leave the promise for the bot's next try.
        let draft = visit.draft(request).await?;
        let promise = visit.take_promise().await?;
        let promise = promise.or_unknown(error::UNKNOWN_MESSAGE)?;
        return visit.keep(promise, draft).await;
    }
    let id = visit.find(&name).await?;
    let (body, files) = visit.read(request).await?;
    let place = (visit.interaction.channel_id, id);
    let draft = change(&visit.view, place, body, files).await?;
    visit.answering().edit(id, draft, false).await.map(Json)
}

async fn delete(
    At((_, _, name)): Place,
    Ask(asked): Ask<Asked>,
    holder: Holder,
) -> Answer<StatusCode> {
    let visit = match holder {
        Holder::Visit(visit) => visit,
        other => return other.hook()?.delete(asked, &name).await,
    };
    let is_original = name == ORIGINAL;
    // Of a promised answer nothing is out yet, so all there is to take back is the promise.
    if !(is_original && visit.take_promise().await?.is_some()) {
        let id = visit.find(&name).await?;
        visit.answering().delete(id).await?;
    }
    if is_original {
        let store = visit.view.store();
        store
            .set_discord_original(visit.interaction.id, None)
            .await?;
    }
    Ok(StatusCode::NO_CONTENT)
}
