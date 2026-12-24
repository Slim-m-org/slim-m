// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::Router;
use axum::body::Body;
use axum::extract::Request;
use axum::routing::post;
use tower::ServiceExt;

use super::*;
use crate::http::finish_writes::finish_writes_within;

#[tokio::test(start_paused = true)]
async fn a_press_gives_up_after_a_while() {
    let (surface, member) = (MessageId::generate(), UserId::generate());
    let first = surface_turn(surface, member).await.ok().unwrap();
    let begun = tokio::time::Instant::now();
    let second = surface_turn(surface, member).await;
    assert!(matches!(second, Err(ApiError::RateLimited { .. })));
    assert_eq!(begun.elapsed(), LONGEST_WAIT);
    drop(first);
    assert!(surface_turn(surface, member).await.is_ok());
}

#[tokio::test(start_paused = true)]
async fn one_member_cannot_queue_without_end_and_leaves_room_for_others() {
    let (surface, member) = (MessageId::generate(), UserId::generate());
    let first = surface_turn(surface, member).await.ok().unwrap();
    let queue = |member, count| -> Vec<_> {
        let press = move || tokio::spawn(async move { surface_turn(surface, member).await });
        (0..count).map(|_| press()).collect()
    };
    let waiting = queue(member, WAITING_PER_MEMBER);
    tokio::task::yield_now().await;
    let begun = tokio::time::Instant::now();
    assert!(surface_turn(surface, member).await.is_err());
    assert_eq!(begun.elapsed(), Duration::ZERO);

    let other = queue(UserId::generate(), 1);
    tokio::task::yield_now().await;
    drop(first);
    for press in waiting.into_iter().chain(other) {
        assert!(press.await.unwrap().is_ok());
    }
    assert!(WAITING.lock().unwrap().is_empty());
}

/// Whoever tries again would otherwise have pressed twice.
#[tokio::test(start_paused = true)]
async fn a_press_whose_caller_leaves_while_it_waits_is_not_made() {
    static MADE: AtomicUsize = AtomicUsize::new(0);
    let (surface, member) = (MessageId::generate(), UserId::generate());
    let press = move || async move {
        let _turn = surface_turn(surface, member).await?;
        MADE.fetch_add(1, Ordering::SeqCst);
        Ok::<_, ApiError>(())
    };
    let app = Router::new().route("/press", post(press));
    let app: Router = finish_writes_within(app, Duration::from_secs(60));
    let request = || Request::post("/press").body(Body::empty()).unwrap();

    let first = surface_turn(surface, member).await.ok().unwrap();
    let waits = tokio::spawn(app.clone().oneshot(request()));
    while WAITING.lock().unwrap().is_empty() {
        tokio::time::sleep(Duration::from_millis(1)).await;
    }
    waits.abort();
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert!(WAITING.lock().unwrap().is_empty());
    drop(first);
    tokio::time::sleep(Duration::from_secs(1)).await;
    assert_eq!(MADE.load(Ordering::SeqCst), 0);
    assert!(app.oneshot(request()).await.unwrap().status().is_success());
    assert_eq!(MADE.load(Ordering::SeqCst), 1);
}
