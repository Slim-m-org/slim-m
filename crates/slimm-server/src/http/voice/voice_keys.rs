// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Cards and sealed keys of an encrypted call (docs/call-encryption.md, sections 5 and 6). The
//! server says who brought a card, passes sealed keys on and cannot open them.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{post, put};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde::{Deserialize, Serialize};
use std::time::Instant;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, AuthedLimited, CALL_KEYS, Json, Query, enforce};
use super::super::messages::parse_uuid;
use super::{voice_held, voice_join_gates};
use crate::ids::{ChannelId, UserId};
use crate::media::to_hex;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::voice::{
    CARD_ID_BYTES, CallKeys, CardFault, CardId, Expected, KeyRefusal, MAX_PEOPLE, RunningCall,
    SEALED_KEY_BYTES, SealedKey, VouchedCard, card_id, check_card,
};

/// Room for a sealed key to each of [`MAX_PEOPLE`], which is about 17 KB.
const BODY_LIMIT: usize = 32 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/voice/card", put(put_card))
        .route(
            "/channels/{channel_id}/voice/keys",
            post(send_keys).get(read_keys),
        )
        .route("/channels/{channel_id}/voice/keys/wanted", post(want_keys))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct PutCardRequest {
    /// Standard base64 of the 86 bytes.
    card: String,
}

#[derive(Serialize)]
struct PersonDto {
    user_id: String,
    card_id: String,
    card: String,
    vouch: String,
    /// The number of the newest key they sent, 0 for none.
    number: u32,
}

#[derive(Serialize)]
struct SealedDto {
    from_card: String,
    sealed: String,
}

#[derive(Serialize)]
struct CallKeysDto {
    call_id: String,
    /// Everybody with a card in the call, the caller included.
    people: Vec<PersonDto>,
    /// The newest keys the server kept for the caller's card.
    keys: Vec<SealedDto>,
    /// Whether `people` is everybody, so that a missing one has left. Not for a minute after the
    /// server started.
    complete: bool,
}

impl From<CallKeys> for CallKeysDto {
    fn from(keys: CallKeys) -> Self {
        Self {
            call_id: keys.call_id.to_string(),
            people: keys
                .people
                .into_iter()
                .map(|person| PersonDto {
                    user_id: person.card.user_id.to_string(),
                    card_id: to_hex(&person.card.id),
                    card: BASE64.encode(person.card.card),
                    vouch: BASE64.encode(person.card.vouch),
                    number: person.number,
                })
                .collect(),
            keys: keys
                .sealed
                .into_iter()
                .map(|(from, sealed)| SealedDto {
                    from_card: to_hex(&from),
                    sealed: BASE64.encode(sealed),
                })
                .collect(),
            complete: keys.is_complete,
        }
    }
}

/// What the heartbeat of an app with a card answers: enough to see what it lacks.
#[derive(Serialize)]
pub(super) struct PulseDto {
    /// Whether the server knows the card; if not, the app brings it again.
    known: bool,
    /// Whether a later app of theirs took its place, which this one leaves the call to.
    replaced: bool,
    complete: bool,
    numbers: Vec<NumberDto>,
}

#[derive(Serialize)]
struct NumberDto {
    card_id: String,
    number: u32,
}

pub(super) fn pulse(
    state: &AppState,
    channel_id: ChannelId,
    user_id: UserId,
    raw_card_id: &str,
) -> Result<PulseDto, ApiError> {
    let card = parse_card_id(raw_card_id)?;
    let keys = state
        .voice
        .encrypted_calls()
        .keys(channel_id, user_id, &card, Instant::now());
    Ok(match keys {
        Ok(keys) => PulseDto {
            known: true,
            replaced: false,
            complete: keys.is_complete,
            numbers: keys
                .people
                .iter()
                .map(|person| NumberDto {
                    card_id: to_hex(&person.card.id),
                    number: person.number,
                })
                .collect(),
        },
        Err(refusal) => PulseDto {
            known: false,
            replaced: refusal == KeyRefusal::Replaced,
            complete: false,
            numbers: Vec::new(),
        },
    })
}

/// Whether the card a goodbye names lost its place to a later app of the same member.
pub(super) fn is_replaced(
    state: &AppState,
    channel_id: ChannelId,
    user_id: UserId,
    raw_card_id: &str,
) -> Result<bool, ApiError> {
    let card = parse_card_id(raw_card_id)?;
    let calls = state.voice.encrypted_calls();
    Ok(calls.is_replaced(channel_id, user_id, &card))
}

/// Takes the caller's card for the running call and gives back the server's vouch for it with
/// everybody else's.
async fn put_card(
    AuthedLimited(ctx): AuthedLimited<CALL_KEYS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<PutCardRequest>,
) -> Result<Json<CallKeysDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    require_in_call(&state, ctx.user_id, channel_id).await?;
    if state.store.is_bot(ctx.user_id).await? {
        return Err(ApiError::ForbiddenBecause("only a person's app has a card"));
    }
    let call = state
        .voice
        .running_call(channel_id)
        .filter(RunningCall::is_encrypted)
        .ok_or_else(|| refusal(KeyRefusal::NoCall))?;
    let bytes = BASE64
        .decode(&req.card)
        .map_err(|_| ApiError::BadRequest("card must be standard base64"))?;
    let expected = Expected {
        call: call.call_id,
        channel: channel_id,
        user: ctx.user_id,
    };
    let card = check_card(&bytes, expected).map_err(|fault| match fault {
        CardFault::Malformed(why) => ApiError::BadRequest(why),
        CardFault::OtherCall => refusal(KeyRefusal::NoCall),
    })?;
    let vouch = state.store.vouch_for_card(&card).await?;
    let vouched = VouchedCard {
        user_id: ctx.user_id,
        id: card_id(&card),
        card,
        vouch,
    };
    let keys = state
        .voice
        .encrypted_calls()
        .put_card(channel_id, call.call_id, vouched, Instant::now())
        .map_err(refusal)?;
    // The access may have gone while the card was signed, and its eviction found no card to take.
    if let Err(err) = require_in_call(&state, ctx.user_id, channel_id).await {
        // A check that failed by itself says nothing about whether they may be here.
        match err {
            ApiError::Forbidden
            | ApiError::Coded {
                status: StatusCode::FORBIDDEN,
                ..
            } => state.voice.take_back_card(channel_id, ctx.user_id),
            _ => state.voice.give_up_card(channel_id, ctx.user_id),
        }
        return Err(err);
    }
    Ok(Json(keys.into()))
}

#[derive(Deserialize)]
struct SendKeysRequest {
    /// The caller's own card.
    card_id: String,
    number: u32,
    keys: Vec<SealedKeyRequest>,
}

#[derive(Deserialize)]
struct SealedKeyRequest {
    to_card: String,
    /// Standard base64 of the 174 bytes.
    sealed: String,
}

async fn send_keys(
    AuthedLimited(ctx): AuthedLimited<CALL_KEYS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<SendKeysRequest>,
) -> Result<StatusCode, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    require_may_stay(&state, ctx.user_id, channel_id).await?;
    let card = parse_card_id(&req.card_id)?;
    if req.number == 0 {
        return Err(ApiError::BadRequest("key numbers begin at 1"));
    }
    if req.keys.is_empty() || req.keys.len() > MAX_PEOPLE {
        return Err(ApiError::BadRequest("send 1 to 50 keys at a time"));
    }
    let boxes = req
        .keys
        .iter()
        .map(|key| Ok((parse_card_id(&key.to_card)?, parse_sealed(&key.sealed)?)))
        .collect::<Result<Vec<_>, ApiError>>()?;
    state
        .voice
        .encrypted_calls()
        .send_keys(channel_id, (ctx.user_id, &card), req.number, boxes)
        .map_err(refusal)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct CardParams {
    card_id: String,
}

async fn read_keys(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(params): Query<CardParams>,
    State(state): State<AppState>,
) -> Result<Json<CallKeysDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    require_may_stay(&state, ctx.user_id, channel_id).await?;
    let card = parse_card_id(&params.card_id)?;
    let keys = state
        .voice
        .encrypted_calls()
        .keys(channel_id, ctx.user_id, &card, Instant::now())
        .map_err(refusal)?;
    Ok(Json(keys.into()))
}

#[derive(Deserialize)]
struct WantKeysRequest {
    card_id: String,
    /// The cards whose owners are to send again.
    from_cards: Vec<String>,
}

async fn want_keys(
    AuthedLimited(ctx): AuthedLimited<CALL_KEYS>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<WantKeysRequest>,
) -> Result<Json<CallKeysDto>, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    require_may_stay(&state, ctx.user_id, channel_id).await?;
    let card = parse_card_id(&req.card_id)?;
    if req.from_cards.is_empty() || req.from_cards.len() > MAX_PEOPLE {
        return Err(ApiError::BadRequest("ask for 1 to 50 cards at a time"));
    }
    let cards = req
        .from_cards
        .iter()
        .map(|raw| parse_card_id(raw))
        .collect::<Result<Vec<_>, _>>()?;
    let keys = state
        .voice
        .encrypted_calls()
        .want_keys(channel_id, (ctx.user_id, &card), &cards, Instant::now())
        .map_err(refusal)?;
    Ok(Json(keys.into()))
}

/// Asked before the call is looked up, so that nobody learns of one they may not see.
async fn require_may_stay(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    let held = voice_held::to_stay(state, user_id, channel_id).await?;
    match held.contains(Permissions::VIEW_CHANNEL.union(Permissions::CONNECT)) {
        true => Ok(()),
        false => Err(ApiError::Forbidden),
    }
}

/// Being in the call, or on the way in with a token just made, with the rights to stay.
async fn require_in_call(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    require_may_stay(state, user_id, channel_id).await?;
    let voice = &state.voice;
    let is_in = !voice.asked_calls().is_used_up(user_id, channel_id)
        && (voice.asked_calls().is_on_the_way(user_id, channel_id)
            || voice.has_heartbeat(user_id, channel_id)
            || voice.live_state().is_present(channel_id, user_id));
    match is_in {
        true => Ok(()),
        // An app that is in the call by the media server's word only waits for its next heartbeat.
        false => Err(voice_join_gates::not_in_call()),
    }
}

fn refusal(refusal: KeyRefusal) -> ApiError {
    let (message, code) = match refusal {
        KeyRefusal::NoCall => ("that encrypted call is over", "call_is_over"),
        KeyRefusal::Full => (
            "This call is full. Encrypted calls hold 50 people.",
            "encrypted_call_full",
        ),
        KeyRefusal::NoCard => ("the call has no card of yours", "card_unknown"),
        KeyRefusal::Replaced => ("you are in this call on another device", "card_replaced"),
        KeyRefusal::OldNumber => ("a newer key was sent already", "key_is_old"),
    };
    ApiError::Coded {
        status: StatusCode::CONFLICT,
        message,
        code,
    }
}

fn parse_card_id(raw: &str) -> Result<CardId, ApiError> {
    let fault = ApiError::BadRequest("a card id is 64 lowercase hex characters");
    let is_hex = |b: u8| matches!(b, b'0'..=b'9' | b'a'..=b'f');
    if raw.len() != CARD_ID_BYTES * 2 || !raw.bytes().all(is_hex) {
        return Err(fault);
    }
    let mut id = [0u8; CARD_ID_BYTES];
    for (at, byte) in id.iter_mut().enumerate() {
        let Ok(value) = u8::from_str_radix(&raw[at * 2..at * 2 + 2], 16) else {
            return Err(fault);
        };
        *byte = value;
    }
    Ok(id)
}

fn parse_sealed(raw: &str) -> Result<SealedKey, ApiError> {
    BASE64
        .decode(raw)
        .ok()
        .and_then(|bytes| <[u8; SEALED_KEY_BYTES]>::try_from(bytes).ok())
        .ok_or(ApiError::BadRequest(
            "a sealed key is 174 bytes of standard base64",
        ))
}
