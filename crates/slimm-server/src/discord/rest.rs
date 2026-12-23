// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's REST addresses. Each area has its own file with its own `routes`.

use std::sync::{Arc, LazyLock};
use std::time::Duration;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Request, State};
use axum::middleware::{from_fn, from_fn_with_state};
use axum::response::{IntoResponse, Response};
use axum::routing::any;
use slimm_discord::error;
use tower::ServiceExt;
use tower_http::timeout::{RequestBodyTimeoutLayer, TimeoutLayer};

use super::Discord;
use super::fault::Fault;
use crate::http::load_limits::{
    BODY_READ_TIMEOUT, INFLIGHT_WAIT, MAX_INFLIGHT_REQUESTS, cap_inflight,
};

mod app_emoji;
mod application;
mod audit_log;
mod bans;
mod caller;
mod channel_edit;
mod channel_order;
mod channel_rights;
mod channels;
mod commands;
mod emoji;
mod followups;
mod gateway_info;
mod guild;
mod guild_edit;
mod hook;
mod hook_posts;
mod interactions;
mod invites;
mod kicks;
mod leftover;
mod limits;
mod member_edit;
mod member_roles;
mod members;
mod messages;
mod never;
mod not_here;
mod overwrites;
mod pins;
mod polls;
mod reactions;
mod role_edit;
mod sounds;
mod spot;
mod thread_edit;
mod thread_lists;
mod thread_members;
mod threads;
mod users;
mod visit;
mod voice_states;
mod webhooks;

/// Long enough for a slow upload of the largest file.
const TIMEOUT: Duration = Duration::from_secs(600);

fn area() -> Router<Discord> {
    Router::new()
        .merge(app_emoji::routes())
        .merge(application::routes())
        .merge(audit_log::routes())
        .merge(bans::routes())
        .merge(channel_edit::routes())
        .merge(channel_order::routes())
        .merge(channel_rights::routes())
        .merge(channels::routes())
        .merge(commands::routes())
        .merge(emoji::routes())
        .merge(followups::routes())
        .merge(gateway_info::routes())
        .merge(guild::routes())
        .merge(guild_edit::routes())
        .merge(interactions::routes())
        .merge(invites::routes())
        .merge(kicks::routes())
        .merge(member_edit::routes())
        .merge(member_roles::routes())
        .merge(members::routes())
        .merge(messages::routes())
        .merge(never::routes())
        .merge(not_here::routes())
        .merge(overwrites::routes())
        .merge(pins::routes())
        .merge(polls::routes())
        .merge(reactions::routes())
        .merge(role_edit::routes())
        .merge(thread_lists::routes())
        .merge(thread_members::routes())
        .merge(threads::routes())
        .merge(sounds::routes())
        .merge(users::routes())
        .merge(voice_states::routes())
        .merge(webhooks::routes())
        .fallback(any(|| async { Fault::from(error::NOT_FOUND) }))
        .method_not_allowed_fallback(|| async { Fault::from(error::METHOD_NOT_ALLOWED) })
}

/// Older ones than Discord still documents: JDA 4 and discordgo 0.24 ask for 8.
const VERSIONS: [&str; 5] = ["v10", "v9", "v8", "v7", "v6"];

/// The same routes under every version libraries ask for, and under none.
pub(crate) fn router(discord: &Discord) -> Router {
    let discord = discord.clone();
    let all = OnFirstCall::new(move || {
        area()
            .layer(from_fn_with_state(discord.clone(), limits::headers))
            .with_state(discord.clone())
    });
    guarded(under_api(all), MAX_INFLIGHT_REQUESTS)
}

/// Routes that are only made when somebody asks for one, and once for all versions: made at the
/// start for each of them they took 2 MiB, and most servers never have a Discord bot.
#[derive(Clone)]
struct OnFirstCall(Arc<LazyLock<Router, Box<dyn FnOnce() -> Router + Send>>>);

impl OnFirstCall {
    fn new(make: impl FnOnce() -> Router + Send + 'static) -> Self {
        Self(Arc::new(LazyLock::new(Box::new(make))))
    }
}

fn under_api(all: OnFirstCall) -> Router {
    Router::new().nest_service("/api", any(plainly_addressed).with_state(all))
}

/// Takes the version off the address, and puts right what discord.js makes of `@me`: `%40me`,
/// which a route takes for the id of somebody.
async fn plainly_addressed(State(all): State<OnFirstCall>, mut request: Request) -> Response {
    let path = request.uri().path();
    let path = path.strip_prefix('/').unwrap_or(path);
    let (first, rest) = path.split_once('/').unwrap_or((path, ""));
    let path = if VERSIONS.contains(&first) {
        rest
    } else {
        path
    };
    let parts = path
        .split('/')
        .map(|part| if part == "%40me" { "@me" } else { part });
    let mut address = format!("/{}", parts.collect::<Vec<_>>().join("/"));
    if let Some(query) = request.uri().query() {
        address = format!("{address}?{query}");
    }
    match address.parse() {
        Ok(uri) => *request.uri_mut() = uri,
        Err(_) => return Fault::from(error::NOT_FOUND).into_response(),
    }
    (**all.0).clone().oneshot(request).await.into_response()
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
        .layer(from_fn(leftover::read_out))
        .layer(RequestBodyTimeoutLayer::new(BODY_READ_TIMEOUT))
}

#[cfg(test)]
mod tests {
    use std::net::SocketAddr;

    use axum::body::{Body, Bytes};
    use axum::extract::{ConnectInfo, Path};
    use axum::http::{Request, Uri};
    use tokio::sync::Notify;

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

    #[tokio::test]
    async fn an_escaped_own_address_is_found_and_still_says_who_calls() {
        let own = any(
            |Path(id): Path<u8>, ConnectInfo(peer): ConnectInfo<SocketAddr>, uri: Uri| async move {
                format!("{id} {peer} {}", uri.query().unwrap_or_default())
            },
        );
        let app = Router::new()
            .route("/of/{id}/{user}", any(|| async { "somebody" }))
            .route("/of/{id}/@me", own);
        let app = under_api(OnFirstCall::new(move || app));
        for (path, said) in [
            ("/api/of/7/@me?a=1", "7 1.2.3.4:5 a=1"),
            ("/api/v10/of/7/@me?a=1", "7 1.2.3.4:5 a=1"),
            ("/api/v6/of/7/%40me", "7 1.2.3.4:5 "),
            ("/api/v5/of/7/@me", ""),
            ("/api/of/7/%40me?a=1", "7 1.2.3.4:5 a=1"),
            ("/api/of/7/%40me2", "somebody"),
        ] {
            let mut asked = Request::get(path).body(Body::empty()).unwrap();
            let peer = SocketAddr::from(([1, 2, 3, 4], 5));
            asked.extensions_mut().insert(ConnectInfo(peer));
            let reply = app.clone().oneshot(asked).await.unwrap();
            let body = axum::body::to_bytes(reply.into_body(), 100).await.unwrap();
            assert_eq!(body, said, "{path}");
        }
    }
}
