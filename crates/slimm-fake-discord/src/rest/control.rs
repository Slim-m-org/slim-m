// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Knobs for the standalone program; tests in Rust use [`Fake`] directly.

use axum::Json;
use axum::extract::{Query, State};
use serde_json::{Value, json};

use super::Fake;
use crate::faults::Plan;

pub async fn faults(State(fake): State<Fake>, Json(plan): Json<Plan>) -> Json<Value> {
    fake.faults().set(plan);
    Json(json!({ "ok": true }))
}

pub async fn asked(State(fake): State<Fake>) -> Json<Value> {
    Json(json!({ "routes": fake.asked(), "files": fake.files_served() }))
}

#[derive(serde::Deserialize)]
pub struct Agree {
    code: String,
}

/// Plays the owner: types the command with a code, then presses the button.
pub async fn agree(State(fake): State<Fake>, Query(agree): Query<Agree>) -> Json<Value> {
    let owner = fake.owner();
    let asked = fake
        .command(owner, "start", Some(&agree.code))
        .await
        .unwrap_or_default();
    let button = asked["data"]["components"][0]["components"][0]["custom_id"].as_str();
    let Some(button) = button else {
        return Json(asked);
    };
    Json(fake.press(owner, button).await.unwrap_or_default())
}
