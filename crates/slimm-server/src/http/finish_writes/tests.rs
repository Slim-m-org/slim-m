// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::extract::State;
use axum::routing::{get, post};
use futures_util::StreamExt;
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

async fn fall() -> StatusCode {
    panic!("on purpose")
}

fn app(gate: &Gate) -> Router {
    let routes = Router::new()
        .route("/write", post(write).get(write))
        .route("/body", post(read_all))
        .route("/space/dock/modules/{id}/install", post(write))
        .route("/fall", post(fall))
        .route("/read", get(|| async { "read" }));
    finish_writes(cap_inflight(routes, 1, Duration::ZERO), ANSWERED).with_state(gate.clone())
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
    let limits = [("/write", 120), (install, MODULE_LIMIT.as_secs())];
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

#[tokio::test]
async fn a_panic_reaches_the_caller() {
    let app = app(&Gate::new());
    let falls = tokio::spawn(app.oneshot(request("POST", "/fall", Body::empty())));
    assert!(falls.await.unwrap_err().is_panic());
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
