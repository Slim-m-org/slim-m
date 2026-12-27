// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The messages of a move. Whoever runs this server speaks them, never an app, so they are in
//! docs/internals.md and not in the API schema, and their routes exist only during a move.

use axum::body::Body;
use axum::extract::{Query, Request, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use futures_util::StreamExt as _;
use serde::Deserialize;
use serde_json::json;

use super::Asked;
use super::arrive::{Announced, Desk, Finish, No};
use super::out::{Extra, Packer};
use crate::http::attachment_range::{ByteRange, parse_range};

/// What is taken in at once, and what a stop can cost.
const PIECE: usize = 4 * 1024 * 1024;
/// The list of extras and the like.
const MOST_WORDS: usize = 1024 * 1024;
const PACK: &str = "application/x-tar";

async fn knows_the_word(State(asked): State<Asked>, request: Request, next: Next) -> Response {
    let given = request.headers().get(header::AUTHORIZATION);
    let given = given.and_then(|value| value.to_str().ok());
    let word = given.and_then(|value| value.strip_prefix("Bearer "));
    if !word.is_some_and(|word| asked.fits(word)) {
        return refused(
            StatusCode::UNAUTHORIZED,
            "that is not the word of this move",
        );
    }
    crate::sleep::visit::known();
    next.run(request).await
}

fn refused(status: StatusCode, error: &str) -> Response {
    (status, Json(json!({ "error": error }))).into_response()
}

pub(super) fn out(packer: Packer, asked: Asked) -> Router {
    Router::new()
        .route("/move/out", get(out_state).post(out_begin))
        .route("/move/out/pack", get(out_pack))
        .layer(axum::extract::DefaultBodyLimit::max(MOST_WORDS))
        .route_layer(middleware::from_fn_with_state(asked, knows_the_word))
        .with_state(packer)
}

async fn out_state(State(packer): State<Packer>) -> Response {
    Json(packer.state()).into_response()
}

async fn out_begin(State(packer): State<Packer>, Json(extras): Json<Vec<Extra>>) -> Response {
    Json(packer.begin(extras)).into_response()
}

async fn out_pack(State(packer): State<Packer>, headers: HeaderMap) -> Response {
    let Some(pack) = packer.pack() else {
        return refused(StatusCode::CONFLICT, "the pack is not ready");
    };
    let tag = format!("\"{}\"", pack.sha256);
    let asked = |name| {
        headers
            .get(name)
            .and_then(|value: &HeaderValue| value.to_str().ok())
    };
    // Of another pack nothing goes on, so all of this one is sent.
    let is_same = asked(header::IF_RANGE).is_none_or(|known| known == tag);
    let range = asked(header::RANGE).filter(|_| is_same);
    let total = pack.bytes;
    let (status, from, to) = match parse_range(range, total) {
        ByteRange::Full => (StatusCode::OK, 0, total),
        ByteRange::Partial { start, end } => (StatusCode::PARTIAL_CONTENT, start, end + 1),
        ByteRange::Unsatisfiable => {
            let said = [(header::CONTENT_RANGE, format!("bytes */{total}"))];
            return (StatusCode::RANGE_NOT_SATISFIABLE, said).into_response();
        }
    };
    let mut pieces = pack.stream(packer.folder(), (from, to));
    let body = futures_util::stream::poll_fn(move |cx| pieces.poll_recv(cx));
    let mut answer = (status, Body::from_stream(body)).into_response();
    let mut say = |name, text: String| {
        if let Ok(value) = HeaderValue::from_str(&text) {
            answer.headers_mut().insert(name, value);
        }
    };
    say(header::CONTENT_TYPE, PACK.to_owned());
    say(header::CONTENT_LENGTH, (to - from).to_string());
    say(header::ACCEPT_RANGES, "bytes".to_owned());
    say(header::ETAG, tag);
    if status == StatusCode::PARTIAL_CONTENT {
        say(
            header::CONTENT_RANGE,
            format!("bytes {from}-{}/{total}", to - 1),
        );
    }
    answer
}

/// While a Space arrives nobody can be in it, so everything else only says so.
pub(super) fn within(router: Router, desk: Desk, asked: Asked) -> Router {
    let routes = Router::new()
        .route("/move/in", get(in_state).post(in_begin).delete(in_forget))
        .route("/move/in/data", put(in_data))
        .route("/move/in/finish", post(in_finish))
        .route_layer(middleware::from_fn_with_state(asked, knows_the_word))
        .with_state(desk);
    let router = router.layer(middleware::from_fn(nobody_yet));
    routes.merge(router)
}

async fn nobody_yet(request: Request, next: Next) -> Response {
    if matches!(request.uri().path(), "/healthz" | "/version") {
        return next.run(request).await;
    }
    let said =
        json!({ "error": "this Space is just moving in and opens soon", "code": "moving_in" });
    (
        StatusCode::SERVICE_UNAVAILABLE,
        [(header::RETRY_AFTER, "30")],
        Json(said),
    )
        .into_response()
}

impl IntoResponse for No {
    fn into_response(self) -> Response {
        match self {
            Self::Because(error) => refused(StatusCode::UNPROCESSABLE_ENTITY, &error),
            Self::NotThere(at) => {
                let said = json!({ "error": "another part is wanted", "at": at });
                (StatusCode::CONFLICT, Json(said)).into_response()
            }
        }
    }
}

async fn in_state(State(desk): State<Desk>) -> Response {
    Json(desk.state()).into_response()
}

async fn in_begin(State(desk): State<Desk>, Json(said): Json<Announced>) -> Result<Response, No> {
    Ok(Json(desk.begin(said).await?).into_response())
}

async fn in_forget(State(desk): State<Desk>) -> Result<Response, No> {
    Ok(Json(desk.forget().await?).into_response())
}

async fn in_finish(State(desk): State<Desk>, Json(asked): Json<Finish>) -> Result<Response, No> {
    Ok(Json(desk.finish(asked).await?).into_response())
}

#[derive(Deserialize)]
struct From {
    at: u64,
}

async fn in_data(
    State(desk): State<Desk>,
    Query(From { at }): Query<From>,
    body: Body,
) -> Result<Response, No> {
    let mut at = at;
    let mut piece = Vec::with_capacity(PIECE);
    let mut data = body.into_data_stream();
    // A connection that breaks still leaves what came over it.
    while let Some(Ok(bytes)) = data.next().await {
        piece.extend_from_slice(&bytes);
        if piece.len() >= PIECE {
            at = desk.put(at, std::mem::take(&mut piece)).await?;
        }
    }
    if !piece.is_empty() {
        at = desk.put(at, piece).await?;
    }
    Ok(Json(json!({ "at": at })).into_response())
}
