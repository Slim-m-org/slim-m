// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::extract::{Path, State};
use axum::routing::{get, post};
use futures_util::StreamExt;
use tokio::io::AsyncWriteExt;
use tokio::sync::Semaphore;
use tower::ServiceExt;

use super::*;
use crate::http::load_limits::cap_inflight;

const ANSWERED: Duration = Duration::from_secs(30);

/// A write that waits in its middle, and counts how far it came.
#[derive(Clone)]
struct Gate {
    go_on: Arc<Semaphore>,
    begun: Arc<AtomicUsize>,
    done: Arc<AtomicUsize>,
}

impl Gate {
    fn new() -> Self {
        Self {
            go_on: Arc::new(Semaphore::new(0)),
            begun: Arc::default(),
            done: Arc::default(),
        }
    }

    fn count(&self) -> (usize, usize) {
        let load = |count: &AtomicUsize| count.load(Ordering::SeqCst);
        (load(&self.begun), load(&self.done))
    }
}

async fn write(State(gate): State<Gate>) -> &'static str {
    gate.begun.fetch_add(1, Ordering::SeqCst);
    let _ = gate.go_on.acquire().await;
    gate.done.fetch_add(1, Ordering::SeqCst);
    "written"
}

/// Counts only a body that it got to the end of.
async fn read_all(State(gate): State<Gate>, body: Body) -> StatusCode {
    gate.begun.fetch_add(1, Ordering::SeqCst);
    match axum::body::to_bytes(body, usize::MAX).await {
        Ok(_) => {
            gate.done.fetch_add(1, Ordering::SeqCst);
            StatusCode::OK
        }
        Err(_) => {
            gate.go_on.add_permits(1);
            StatusCode::BAD_REQUEST
        }
    }
}

/// As a route does that looks at the database before it reads its body.
async fn read_late(State(gate): State<Gate>, body: Body) -> StatusCode {
    tokio::time::sleep(Duration::from_millis(300)).await;
    read_all(State(gate), body).await
}

async fn write_as(
    State(gate): State<Gate>,
    Path(who): Path<String>,
) -> Result<&'static str, ApiError> {
    belongs_to(&who)?;
    Ok(write(State(gate)).await)
}

/// Counted as begun before it is known whose it is.
async fn write_as_late(
    State(gate): State<Gate>,
    Path(who): Path<String>,
) -> Result<&'static str, ApiError> {
    gate.begun.fetch_add(1, Ordering::SeqCst);
    tokio::time::sleep(Duration::from_millis(300)).await;
    belongs_to(&who)?;
    let _ = gate.go_on.acquire().await;
    gate.done.fetch_add(1, Ordering::SeqCst);
    Ok("written")
}

/// As a webhook does: first the address, and the principal once the token is known.
async fn write_as_webhook(State(gate): State<Gate>) -> Result<&'static str, ApiError> {
    belongs_to("ip:1")?;
    gate.begun.fetch_add(1, Ordering::SeqCst);
    let _ = gate.go_on.acquire().await;
    belongs_to("u:hook")?;
    let _ = gate.go_on.acquire_many(2).await;
    gate.done.fetch_add(1, Ordering::SeqCst);
    Ok("written")
}

async fn fall() -> StatusCode {
    panic!("on purpose")
}

fn app(gate: &Gate) -> Router {
    let routes = Router::new()
        .route("/write", post(write).get(write))
        .route("/body", post(read_all))
        .route("/space/dock/modules/{id}/install", post(write))
        .route("/fall", post(fall))
        .route("/late", post(read_late))
        .route("/read", get(|| async { "read" }));
    cap_inflight(finish_writes(routes, ANSWERED), 1, Duration::ZERO).with_state(gate.clone())
}

fn request(method: &str, path: &str, body: Body) -> Request {
    let request = Request::builder().method(method).uri(path);
    request.body(body).unwrap()
}

/// Polls the request until its handler has begun, and gives up on it.
async fn begin_and_leave(app: &Router, gate: &Gate, request: Request) {
    let waits = tokio::spawn(app.clone().oneshot(request));
    while gate.count().0 == 0 {
        tokio::time::sleep(Duration::from_millis(1)).await;
    }
    waits.abort();
    assert!(waits.await.unwrap_err().is_cancelled());
}

#[tokio::test(start_paused = true)]
async fn a_write_goes_on_without_its_caller_and_a_read_does_not() {
    for (method, done) in [("POST", 1), ("GET", 0)] {
        let gate = Gate::new();
        let app = app(&gate);
        begin_and_leave(&app, &gate, request(method, "/write", Body::empty())).await;
        gate.go_on.add_permits(1);
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(gate.count(), (1, done), "{method}");
    }
}

#[tokio::test(start_paused = true)]
async fn its_place_is_taken_until_it_ends() {
    let gate = Gate::new();
    let app = app(&gate);
    let read = || async {
        let answer = app.clone().oneshot(request("GET", "/read", Body::empty()));
        answer.await.unwrap().status()
    };
    begin_and_leave(&app, &gate, request("POST", "/write", Body::empty())).await;
    assert_eq!(read().await, StatusCode::SERVICE_UNAVAILABLE);
    gate.go_on.add_permits(1);
    tokio::time::sleep(Duration::from_secs(1)).await;
    assert_eq!(read().await, StatusCode::OK);
}

#[tokio::test(start_paused = true)]
async fn a_write_that_never_ends_is_cut_off_and_one_for_a_module_much_later() {
    let install = "/space/dock/modules/dice/install";
    let limits = [
        ("/write", 120),
        (install, (MODULE_LIMIT + TIME_FOR_THE_ROW).as_secs()),
    ];
    for (path, seconds) in limits {
        let gate = Gate::new();
        let begun = tokio::time::Instant::now();
        let answer = app(&gate).oneshot(request("POST", path, Body::empty()));
        let answer = answer.await.unwrap();
        assert_eq!(answer.status(), StatusCode::GATEWAY_TIMEOUT);
        assert_eq!(begun.elapsed().as_secs(), seconds, "{path}");
        gate.go_on.add_permits(1);
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(gate.count(), (1, 0), "{path}");
    }
}

/// The handler must neither wait for the rest nor take the first half for the whole.
#[tokio::test(start_paused = true)]
async fn half_a_body_fails_once_its_caller_is_gone() {
    let gate = Gate::new();
    let half = futures_util::stream::iter([Ok::<_, std::io::Error>("half")]);
    let body = Body::from_stream(half.chain(futures_util::stream::pending()));
    begin_and_leave(&app(&gate), &gate, request("POST", "/body", body)).await;
    let failed = tokio::time::timeout(Duration::from_secs(1), gate.go_on.acquire()).await;
    assert!(failed.is_ok(), "the handler still waits");
    assert_eq!(gate.count(), (1, 0));
}

#[tokio::test]
async fn a_whole_body_arrives_whole() {
    let gate = Gate::new();
    let parts = futures_util::stream::iter(["to", "ge", "ther"].map(Ok::<_, std::io::Error>));
    for body in [Body::from("whole"), Body::from_stream(parts), Body::empty()] {
        let answer = app(&gate).oneshot(request("POST", "/body", body)).await;
        assert_eq!(answer.unwrap().status(), StatusCode::OK);
    }
    assert_eq!(gate.count(), (3, 3));
}

/// What the server does over a connection: the head and `body` in one go, then the end.
async fn send_and_close(app: Router, declared: usize, body: &str) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = app.layer(from_fn(crate::http::upload_drain::drain_unread_body));
    let never = (
        crate::sleep::Door::shut(),
        std::future::pending(),
        std::future::ready(()),
    );
    let server = crate::serve::serve(listener.into(), app, never, 8);
    tokio::spawn(async move { server.await.unwrap() });
    let mut caller = tokio::net::TcpStream::connect(addr).await.unwrap();
    let request =
        format!("POST /late HTTP/1.1\r\nHost: x\r\nContent-Length: {declared}\r\n\r\n{body}");
    caller.write_all(request.as_bytes()).await.unwrap();
}

#[tokio::test]
async fn a_whole_body_counts_although_its_caller_left_at_once() {
    for (declared, done) in [(5, 1), (9, 0)] {
        let gate = Gate::new();
        send_and_close(app(&gate), declared, "whole").await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(gate.count(), (1, done), "{declared} bytes declared");
    }
}

/// Begins `calls` together and lets all their callers go.
async fn all_left(app: &Router, gate: &Gate, calls: &[&'static str]) {
    let begun = gate.count().0 + calls.len();
    let waits: Vec<_> = calls
        .iter()
        .map(|path| tokio::spawn(app.clone().oneshot(request("POST", path, Body::empty()))))
        .collect();
    while gate.count().0 < begun {
        tokio::time::sleep(Duration::from_millis(1)).await;
    }
    waits.iter().for_each(tokio::task::JoinHandle::abort);
    tokio::time::sleep(Duration::from_secs(1)).await;
}

/// `/late-mine` learns whose it is, before it writes, only after its caller has left.
#[tokio::test(start_paused = true)]
async fn an_account_with_several_going_alone_begins_no_more_and_loses_none() {
    let begun = ALONE_PER_ACCOUNT + 2;
    let cases = [
        ("/mine/u:1", begun),
        ("/late-mine/u:1", ALONE_PER_ACCOUNT),
        ("/mine/ip:1", begun),
    ];
    for (path, go_on) in cases {
        let gate = Gate::new();
        let routes = Router::new()
            .route("/mine/{who}", post(write_as))
            .route("/late-mine/{who}", post(write_as_late));
        let app = finish_writes(routes, ANSWERED).with_state(gate.clone());
        all_left(&app, &gate, &vec![path; begun]).await;

        let one_more = || app.clone().oneshot(request("POST", path, Body::empty()));
        let refused = one_more().await.unwrap();
        assert_eq!(refused.status(), StatusCode::TOO_MANY_REQUESTS, "{path}");
        assert!(refused.headers().contains_key(header::RETRY_AFTER));

        gate.go_on.add_permits(1);
        let somebody_else = app
            .clone()
            .oneshot(request("POST", "/mine/u:2", Body::empty()));
        assert_eq!(somebody_else.await.unwrap().status(), StatusCode::OK);
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(gate.count().1, go_on + 1, "{path}: one was cut");
        assert!(alone().is_empty());
        assert_eq!(one_more().await.unwrap().status(), StatusCode::OK);
    }
}

#[tokio::test(start_paused = true)]
async fn an_account_counts_more_than_the_address_it_came_from() {
    let caller = Caller::new(false);
    assert!(caller.is("ip:1").is_ok() && caller.is("u:1").is_ok() && caller.is("ip:1").is_ok());
    caller.has_left.cancel();
    caller.count_once_left().await;
    assert_eq!(*alone(), HashMap::from([("u:1".to_owned(), 1)]));
    drop(caller);
    assert!(alone().is_empty());
}

#[tokio::test(start_paused = true)]
async fn a_webhook_left_alone_moves_from_its_address_to_its_principal() {
    let gate = Gate::new();
    let routes = Router::new().route("/hook", post(write_as_webhook));
    let app = finish_writes(routes, ANSWERED).with_state(gate.clone());
    all_left(&app, &gate, &["/hook"]).await;
    assert_eq!(*alone(), HashMap::from([("ip:1".to_owned(), 1)]));

    gate.go_on.add_permits(1);
    tokio::time::sleep(Duration::from_secs(1)).await;
    assert_eq!(*alone(), HashMap::from([("u:hook".to_owned(), 1)]));

    gate.go_on.add_permits(1);
    tokio::time::sleep(Duration::from_secs(1)).await;
    assert_eq!(gate.count(), (1, 1));
    assert!(alone().is_empty());
}

/// With the hook of the real server, which ends the process for a panic outside a request.
#[tokio::test]
async fn a_panic_is_answered_and_ends_nothing_else() {
    crate::http::panic_guard::install_hook();
    let app = crate::http::guard_panics(app(&Gate::new()));
    let fall = || app.clone().oneshot(request("POST", "/fall", Body::empty()));
    let answer = fall().await.unwrap();
    assert_eq!(answer.status(), StatusCode::INTERNAL_SERVER_ERROR);

    let mut left = Box::pin(fall());
    let _ = futures_util::poll!(&mut left);
    drop(left);
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(
        fall().await.unwrap().status(),
        StatusCode::INTERNAL_SERVER_ERROR
    );
}

/// The count belongs to the process, which nextest gives every test for itself.
#[tokio::test(start_paused = true)]
async fn the_shutdown_waits_for_what_is_under_way() {
    let gate = Gate::new();
    let app = app(&gate);
    begin_and_leave(&app, &gate, request("POST", "/write", Body::empty())).await;
    let finished = tokio::spawn(all_finished());
    tokio::time::sleep(Duration::from_secs(5)).await;
    assert!(!finished.is_finished());
    gate.go_on.add_permits(1);
    finished.await.unwrap();
    assert_eq!(gate.count(), (1, 1));
}
