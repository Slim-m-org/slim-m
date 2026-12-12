// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A trial account made, kept and deleted, with the space setting put back off afterwards.

use serde_json::json;

use crate::response_contract::world::{Contract, Payload};

use super::{PASSWORD, text};

pub(super) async fn trial_calls(c: &mut Contract, root: &str) {
    let on = json!({"trial_accounts": true});
    c.json("updateSpaceSettings", "PATCH", "/space/settings", root, on)
        .await;
    let invite = c
        .json(
            "createInvite",
            "POST",
            "/invites",
            root,
            json!({"max_uses": 1, "allow_trial": true}),
        )
        .await;
    let trial = c
        .call(
            "createTrialAccount",
            "POST",
            "/auth/trial",
            None,
            Payload::Json(json!({
                "invite_code": text(&invite, "code"),
                "username": "visitor",
                "device_name": "browser",
            })),
        )
        .await;
    let token = text(&trial, "access_token");
    c.json(
        "keepTrialAccount",
        "POST",
        "/account/keep",
        &token,
        json!({"password": PASSWORD}),
    )
    .await;
    c.json(
        "deleteAccount",
        "DELETE",
        "/account",
        &token,
        json!({"password": PASSWORD}),
    )
    .await;
    let off = json!({"trial_accounts": false});
    c.json("updateSpaceSettings", "PATCH", "/space/settings", root, off)
        .await;
}
