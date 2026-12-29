// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Two people who wait to be let in, one of each answer, with every step put back off afterwards.

use serde_json::json;

use crate::response_contract::world::{Contract, Payload};

use super::{signup, text};

pub(super) async fn join_checks(c: &mut Contract, root: &str) {
    c.bare("getJoinChecks", "GET", "/space/join-checks", root)
        .await;
    let policy = json!({"join_policy": "open"});
    c.json(
        "updateSpaceSettings",
        "PATCH",
        "/space/settings",
        root,
        policy,
    )
    .await;
    let on = json!({"approval": true, "email": true, "returning": "on"});
    c.json("patchJoinChecks", "PATCH", "/space/join-checks", root, on)
        .await;

    let mut waiting = Vec::new();
    for name in ["hopeful", "unlucky"] {
        let form = Payload::Json(signup(name, "browser", None));
        let person = c
            .call("register", "POST", "/auth/register", None, form)
            .await;
        waiting.push((text(&person, "user_id"), text(&person, "access_token")));
    }
    let (hopeful, token) = &waiting[0];
    let address = json!({"address": "hopeful@example.org"});
    c.json("sendJoinEmailCode", "POST", "/join/email", token, address)
        .await;
    c.bare("getJoinStatus", "GET", "/join/status", token).await;
    let requests = "/join/requests?limit=1";
    c.bare("listJoinRequests", "GET", requests, root).await;
    let accept = format!("/join/requests/{hopeful}/accept");
    c.bare("acceptJoinRequest", "POST", &accept, root).await;
    // In by now, so any code is answered with the state they are in.
    let code = json!({"code": "123456"});
    c.json(
        "confirmJoinEmailCode",
        "POST",
        "/join/email/confirm",
        token,
        code,
    )
    .await;
    let decline = format!("/join/requests/{}/decline", waiting[1].0);
    let why = json!({"reason": "not known here"});
    c.json("declineJoinRequest", "POST", &decline, root, why)
        .await;

    let off = json!({"approval": false, "email": false, "returning": "auto"});
    c.json("patchJoinChecks", "PATCH", "/space/join-checks", root, off)
        .await;
    let policy = json!({"join_policy": "invite"});
    c.json(
        "updateSpaceSettings",
        "PATCH",
        "/space/settings",
        root,
        policy,
    )
    .await;
}
