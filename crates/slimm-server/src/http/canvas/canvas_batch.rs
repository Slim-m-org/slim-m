// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing up to [`MAX_BATCH_OBJECTS`] objects in one request, for bots that draw many.
//!
//! Every object passes the checks a single place does, the whole batch lands in one
//! transaction or not at all, and each placed object fans out as the same
//! `ObjectPlaced` event, so a client needs nothing new to draw it.

use std::collections::HashSet;
use std::sync::Arc;

use axum::extract::{Path, State};
use axum::http::request::Parts;
use serde::{Deserialize, Serialize};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, CANVAS_BATCH, Json, enforce_weighted};
use super::super::messages::parse_uuid;
use super::super::new_account::{self, Act};
use super::CanvasObjectDto;
use super::canvas_write::{PlaceParams, ensure_may_draw, place_error_api, validate_place};
use crate::hub::{CanvasEvent, Event};
use crate::ids::{CanvasObjectId, ChannelId};
use crate::ratelimit::Class;
use crate::store::{BatchError, BatchItem, CanvasObject, PlaceError};

/// Most objects one batch may carry.
pub(in crate::http) const MAX_BATCH_OBJECTS: usize = 200;

/// The whole batch body: 200 objects at the props ceiling plus their envelopes.
pub(in crate::http) const MAX_BATCH_BODY_BYTES: usize = 1024 * 1024;

#[derive(Deserialize)]
pub(in crate::http) struct BatchParams {
    objects: Vec<PlaceParams>,
}

#[derive(Serialize)]
pub(in crate::http) struct BatchDto {
    objects: Vec<CanvasObjectDto>,
}

/// `POST /channels/{channel_id}/canvas/objects/batch`.
///
/// Charged [`Class::CanvasBatch`] by object count. Idempotent per object id: a retried
/// batch answers with the stored rows and publishes nothing for them.
pub(in crate::http) async fn place_batch(
    AuthedLimited(ctx): AuthedLimited<CANVAS_BATCH>,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(params): Json<BatchParams>,
) -> Result<(axum::http::StatusCode, Json<BatchDto>), ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let count = params.objects.len();
    if count == 0 || count > MAX_BATCH_OBJECTS {
        return Err(ApiError::BadRequest("a batch holds 1 to 200 objects"));
    }
    // The extractor charged the first object before the body; the rest of the count follows.
    if count > 1 {
        enforce_weighted(&state, &parts, &ctx, Class::CanvasBatch, (count - 1) as f64)?;
    }
    ensure_may_draw(&state, ctx.user_id, channel_id).await?;

    let mut seen = HashSet::with_capacity(count);
    let mut ids = Vec::with_capacity(count);
    let mut validated = Vec::with_capacity(count);
    for (index, object) in params.objects.into_iter().enumerate() {
        let id = CanvasObjectId(parse_uuid(&object.id)?);
        if !seen.insert(id) {
            return Err(ApiError::BadRequestDetail(format!(
                "object {index} repeats an id in this batch"
            )));
        }
        let place = validate_place(object).map_err(|error| indexed(error, index))?;
        if place.module_tile.is_some() {
            return Err(indexed(
                ApiError::BadRequest("a module tile is placed on its own, not in a batch"),
                index,
            ));
        }
        ids.push(id);
        validated.push(place);
    }
    let props: Vec<&str> = validated.iter().map(|place| place.props.as_str()).collect();
    new_account::ask(&state, ctx.user_id, Act::Show(&props)).await?;
    if validated.iter().any(|place| place.attachment.is_some()) {
        new_account::ask(&state, ctx.user_id, Act::Attach).await?;
    }
    let items: Vec<BatchItem<'_>> = ids
        .iter()
        .zip(&validated)
        .map(|(&id, place)| BatchItem {
            id,
            request: place.request(),
        })
        .collect();

    let placed = state
        .store
        .place_canvas_objects(channel_id, ctx.user_id, &items)
        .await
        .map_err(|BatchError { index, error }| match error {
            PlaceError::EdgeEndMissing => ApiError::BadRequestDetail(format!(
                "object {index}: a connection's end is not on the board or placed earlier in this batch"
            )),
            error => indexed(place_error_api(error), index),
        })?;

    publish_paced(
        state.hub.clone(),
        channel_id,
        placed
            .iter()
            .filter(|placement| placement.fresh)
            .map(|placement| Arc::new(placement.object.clone()))
            .collect(),
    );
    Ok((
        axum::http::StatusCode::CREATED,
        Json(BatchDto {
            objects: placed
                .into_iter()
                .map(|placement| CanvasObjectDto::from(placement.object))
                .collect(),
        }),
    ))
}

/// Fans the placed objects out at once while subscribers keep up, and hands the rest to a
/// detached paced task once one falls behind, so a max-size batch cannot push it past the
/// channel capacity and a dropped request cannot strand a commit.
/// A stuck receiver keeps the backlog high, so each batch can reach viewers up to 2 s late.
fn publish_paced(hub: crate::hub::Hub, channel_id: ChannelId, objects: Vec<Arc<CanvasObject>>) {
    let mut objects = objects.into_iter();
    while !hub.publish_backlogged() {
        let Some(object) = objects.next() else {
            return;
        };
        hub.publish(Event::Canvas(CanvasEvent::ObjectPlaced {
            channel_id,
            object,
        }));
    }
    crate::sleep::work::spawn("canvas", async move {
        let mut paced = true;
        for object in objects {
            paced = paced && hub.wait_for_publish_headroom().await;
            hub.publish(Event::Canvas(CanvasEvent::ObjectPlaced {
                channel_id,
                object,
            }));
        }
    });
}

/// Names the object a refusal is about, keeping its status.
fn indexed(error: ApiError, index: usize) -> ApiError {
    match error {
        ApiError::BadRequest(message) => {
            ApiError::BadRequestDetail(format!("object {index}: {message}"))
        }
        ApiError::Conflict(message) => {
            ApiError::ConflictDetail(format!("object {index}: {message}"))
        }
        other => other,
    }
}
