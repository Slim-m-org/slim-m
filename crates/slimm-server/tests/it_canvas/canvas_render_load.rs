// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The board render under a hostile board (decision 0147): bounded work, bounded output, and a slot that comes back.

use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::{set_render_deadline, try_hold_render_slots};

use crate::canvas_edges::{Rig, rig};
use crate::canvas_render::SERIAL;

const WHOLE_BOARD: &str = "min_x=-960&min_y=-540&max_x=2880&max_y=1620";

/// Narrow, tall notes and wide text boxes of near-maximum text, the shapes that make wrapping and line counts blow up.
async fn hostile_board(rig: &Rig) {
    let prose = "word ".repeat(800);
    for column in 0..300u32 {
        let x = -950.0 + f64::from(column % 80) * 45.0 + f64::from(column / 80);
        rig.quick(
            "note",
            (x, -530.0, 17.0, 2000.0),
            json!({ "text": prose, "size": "small" }),
        )
        .await;
    }
    let long_word = "x".repeat(4_000);
    for row in 0..100u32 {
        let y = -530.0 + f64::from(row) * 2.0;
        rig.quick(
            "text",
            (-950.0, y, 3500.0, 1900.0),
            json!({ "text": long_word, "size": "small" }),
        )
        .await;
    }
}

fn error_code(body: &[u8]) -> Value {
    serde_json::from_slice::<Value>(body).map_or(Value::Null, |v| v["code"].clone())
}

#[tokio::test]
async fn a_hostile_board_is_cut_to_the_budget_and_the_cap_and_answers_in_time() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    hostile_board(&rig).await;

    let started = Instant::now();
    let answer = rig
        .render(&format!("{WHOLE_BOARD}&scale=0.5&format=svg"))
        .await;
    assert_eq!(
        answer.status,
        StatusCode::OK,
        "{}",
        String::from_utf8_lossy(&answer.body[..answer.body.len().min(200)])
    );
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "{:?}",
        started.elapsed()
    );
    assert_eq!(answer.header("x-canvas-truncated"), "true");
    assert!(
        answer.body.len() <= 8 * 1024 * 1024,
        "{}",
        answer.body.len()
    );
    assert!(answer.text().matches("<text ").count() <= 6_000);
}

#[tokio::test]
async fn a_hostile_board_still_rasterises_to_a_png_of_the_asked_size() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    hostile_board(&rig).await;
    set_render_deadline(Duration::from_secs(120));
    let answer = rig.render(&format!("{WHOLE_BOARD}&scale=0.25")).await;
    set_render_deadline(Duration::from_secs(2));
    assert_eq!(answer.status, StatusCode::OK);
    assert_eq!(answer.header("x-canvas-truncated"), "true");
    let decoded = image::load_from_memory(&answer.body).unwrap();
    assert_eq!((decoded.width(), decoded.height()), (960, 540));
}

#[tokio::test]
async fn a_render_that_times_out_gives_its_slot_back_at_once() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    hostile_board(&rig).await;

    set_render_deadline(Duration::from_millis(1));
    let slow = rig
        .render(&format!("{WHOLE_BOARD}&scale=0.5&format=svg"))
        .await;
    set_render_deadline(Duration::from_secs(2));
    assert_eq!(slow.status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(error_code(&slow.body), "canvas_render_timeout");

    let waited = Instant::now();
    let freed = loop {
        if let Some(held) = try_hold_render_slots() {
            break Some(held);
        }
        if waited.elapsed() > Duration::from_millis(500) {
            break None;
        }
        tokio::time::sleep(Duration::from_millis(5)).await;
    };
    assert!(
        freed.is_some(),
        "both slots were not free half a second after the timeout"
    );
    drop(freed);
    let next = rig
        .render("min_x=0&min_y=0&max_x=100&max_y=100&format=svg")
        .await;
    assert_eq!(
        next.status,
        StatusCode::OK,
        "a second render takes a slot right after"
    );
}
