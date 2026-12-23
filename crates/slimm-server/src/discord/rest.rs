// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's REST addresses. Each area has its own file with its own `routes`.

use std::time::Duration;

use axum::Router;
use axum::extract::DefaultBodyLimit;
use axum::middleware::{from_fn, from_fn_with_state};
use axum::routing::any;
use slimm_discord::error;
use tower_http::timeout::{RequestBodyTimeoutLayer, TimeoutLayer};

use super::Discord;
use super::fault::Fault;
use crate::http::load_limits::{
    BODY_READ_TIMEOUT, INFLIGHT_WAIT, MAX_INFLIGHT_REQUESTS, cap_inflight,
};

mod application;
mod bans;
mod caller;
mod channel_edit;
mod channel_order;
mod channels;
mod commands;
mod followups;
mod gateway_info;
mod guild;
mod guild_edit;
mod guild_facts;
mod interactions;
mod invites;
mod kicks;
mod limits;
mod member_edit;
mod member_roles;
mod members;
mod messages;
mod not_here;
mod overwrites;
mod pins;
mod reactions;
mod role_edit;
mod spot;
mod thread_edit;
mod thread_lists;
mod thread_members;
mod threads;
mod users;
mod visit;
mod voice_states;

/// Long enough for a slow upload of the largest file.
const TIMEOUT: Duration = Duration::from_secs(600);

fn area() -> Router<Discord> {
    Router::new()
        .merge(application::routes())
        .merge(bans::routes())
        .merge(channel_edit::routes())
        .merge(channel_order::routes())
        .merge(channels::routes())
        .merge(commands::routes())
        .merge(followups::routes())
        .merge(gateway_info::routes())
        .merge(guild::routes())
        .merge(guild_edit::routes())
        .merge(guild_facts::routes())
        .merge(interactions::routes())
        .merge(invites::routes())
        .merge(kicks::routes())
        .merge(member_edit::routes())
        .merge(member_roles::routes())
        .merge(members::routes())
        .merge(messages::routes())
        .merge(not_here::routes())
        .merge(overwrites::routes())
        .merge(pins::routes())
        .merge(reactions::routes())
        .merge(role_edit::routes())
        .merge(thread_lists::routes())
        .merge(thread_members::routes())
        .merge(threads::routes())
        .merge(users::routes())
        .merge(voice_states::routes())
        .fallback(any(|| async { Fault::from(error::NOT_FOUND) }))
        .method_not_allowed_fallback(|| async { Fault::from(error::METHOD_NOT_ALLOWED) })
}

/// Older ones than Discord still documents: JDA 4 and discordgo 0.24 ask for 8.
const VERSIONS: [&str; 6] = [
    "/api/v10", "/api/v9", "/api/v8", "/api/v7", "/api/v6", "/api",
];

/// The same routes under every version libraries ask for, and under none.
pub(crate) fn router(discord: &Discord) -> Router {
    let all = VERSIONS
        .into_iter()
        .fold(Router::new(), |all, at| all.nest(at, area()));
    let all = all
        .layer(from_fn_with_state(discord.clone(), limits::headers))
        .with_state(discord.clone());
    guarded(all, MAX_INFLIGHT_REQUESTS)
}

/// Bounds how many calls run at once and how long each may. A call goes on without the one who
/// made it, so its place is held by the call and not by the connection.
fn guarded(all: Router, at_once: usize) -> Router {
    let timed = all
        .layer(DefaultBodyLimit::disable())
        .layer(TimeoutLayer::with_status_code(
            axum::http::StatusCode::GATEWAY_TIMEOUT,
            TIMEOUT,
        ));
    cap_inflight(timed, at_once, INFLIGHT_WAIT)
        .layer(from_fn(limits::finish))
        .layer(RequestBodyTimeoutLayer::new(BODY_READ_TIMEOUT))
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use axum::body::{Body, Bytes};
    use axum::http::Request;
    use tokio::sync::Notify;
    use tower::ServiceExt;

    use super::*;

    fn call(body: Body) -> Request<Body> {
        Request::post("/").body(body).unwrap()
    }

    /// Otherwise whoever hangs up at once could have any number of calls running.
    #[tokio::test(start_paused = true)]
    async fn a_call_keeps_its_place_when_its_caller_hangs_up() {
        let done = Arc::new(Notify::new());
        let wait = done.clone();
        let slow = any(move || async move { wait.notified().await });
        let app = guarded(Router::new().route("/", slow), 1);
        let first = app.clone().oneshot(call(Body::empty()));
        let hung_up = tokio::time::timeout(Duration::from_secs(1), first).await;
        assert!(hung_up.is_err());
        let second = app.clone().oneshot(call(Body::empty())).await.unwrap();
        assert_eq!(second.status(), 503);
        done.notify_one();
        tokio::task::yield_now().await;
        let third = tokio::spawn(app.oneshot(call(Body::empty())));
        tokio::task::yield_now().await;
        done.notify_one();
        assert_eq!(third.await.unwrap().unwrap().status(), 200);
    }

    #[tokio::test(start_paused = true)]
    async fn a_body_that_stops_coming_ends_the_call() {
        let read = any(|body: Body| async move {
            let whole = axum::body::to_bytes(body, usize::MAX).await;
            axum::http::StatusCode::from_u16(if whole.is_ok() { 200 } else { 408 }).unwrap()
        });
        let app = guarded(Router::new().route("/", read), 1);
        let begin = tokio::time::Instant::now();
        let first = futures_util::stream::iter([Ok::<_, std::io::Error>(Bytes::from("a"))]);
        let never = futures_util::stream::pending();
        let body = Body::from_stream(futures_util::StreamExt::chain(first, never));
        assert_eq!(app.oneshot(call(body)).await.unwrap().status(), 408);
        assert!(begin.elapsed() < 2 * BODY_READ_TIMEOUT);
    }
}
