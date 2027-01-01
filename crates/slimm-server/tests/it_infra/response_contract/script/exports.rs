// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Data exports, in call order: start, watch until the archive is ready,
//! download it, then delete it. The space export is started last and left to
//! finish in the background.

use std::time::Duration;

use serde_json::json;

use crate::response_contract::world::{Contract, Payload};

use super::{PASSWORD, text};

pub(crate) async fn export_calls(c: &mut Contract, root: &str) {
    let started = c
        .json(
            "startMemberExport",
            "POST",
            "/exports/member",
            root,
            json!({ "password": PASSWORD }),
        )
        .await;
    let id = text(&started, "id");
    space_list_calls(c, root).await;
    wait_until_ready(c, root, &id).await;
    c.get("listExports", "/exports", root).await;
    c.get("downloadExport", &format!("/exports/{id}/download"), root)
        .await;
    let link = c
        .json(
            "createDownloadLink",
            "POST",
            "/downloads/links",
            root,
            json!({ "kind": "export", "id": id }),
        )
        .await;
    c.call(
        "redeemDownloadLink",
        "GET",
        &text(&link, "path"),
        None,
        Payload::None,
    )
    .await;
    c.bare("deleteExport", "DELETE", &format!("/exports/{id}"), root)
        .await;
    c.json(
        "startSpaceExport",
        "POST",
        "/exports/space",
        root,
        json!({ "password": PASSWORD }),
    )
    .await;
}

async fn wait_until_ready(c: &mut Contract, root: &str, id: &str) {
    for _ in 0..400 {
        let export = c.get("getExport", &format!("/exports/{id}"), root).await;
        match export["status"].as_str() {
            Some("ready") => return,
            Some("failed") => panic!("the member export failed: {export}"),
            _ => tokio::time::sleep(Duration::from_millis(25)).await,
        }
    }
    panic!("the member export never finished");
}

/// The sealed list of Spaces, which the archive above has a file for.
async fn space_list_calls(c: &mut Contract, root: &str) {
    c.get("getSpaceList", "/me/space-list", root).await;
    let proof = "BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=";
    let body = json!({ "sealed": "bG9ja2Vk", "proof": proof, "password": PASSWORD });
    c.json("putSpaceList", "PUT", "/me/space-list", root, body)
        .await;
    c.get("getSpaceList", "/me/space-list", root).await;
    let body = json!({ "proof": proof });
    c.json("openSpaceList", "POST", "/me/space-list/open", root, body)
        .await;
    c.bare("deleteSpaceList", "DELETE", "/me/space-list", root)
        .await;
}
