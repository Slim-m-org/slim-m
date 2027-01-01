// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resumable uploads end to end, one discarded and one completed, and the
//! admin's attachment size limit read, changed and cleared.

use serde_json::json;

use super::{PNG, text};
use crate::response_contract::world::{Contract, Payload};

pub(super) async fn upload_session_calls(c: &mut Contract, root: &str) {
    let open = json!({"filename": "big.png", "size": PNG.len()});
    let dropped = c
        .json(
            "createUploadSession",
            "POST",
            "/attachments/uploads",
            root,
            open.clone(),
        )
        .await;
    c.bare(
        "discardUploadSession",
        "DELETE",
        &format!("/attachments/uploads/{}", text(&dropped, "id")),
        root,
    )
    .await;

    let session = c
        .json(
            "createUploadSession",
            "POST",
            "/attachments/uploads",
            root,
            open,
        )
        .await;
    let id = text(&session, "id");
    c.call(
        "appendUploadPart",
        "PUT",
        &format!("/attachments/uploads/{id}?offset=0"),
        Some(root),
        Payload::Bytes(PNG.to_vec()),
    )
    .await;
    c.get(
        "getUploadSession",
        &format!("/attachments/uploads/{id}"),
        root,
    )
    .await;
    c.bare(
        "completeUploadSession",
        "POST",
        &format!("/attachments/uploads/{id}/complete"),
        root,
    )
    .await;

    c.get("getSpaceAttachmentLimit", "/space/attachment-limit", root)
        .await;
    c.json(
        "updateSpaceAttachmentLimit",
        "PATCH",
        "/space/attachment-limit",
        root,
        json!({"max_bytes": 0}),
    )
    .await;

    c.get("getSpaceMediaCompression", "/space/media-compression", root)
        .await;
    c.json(
        "updateSpaceMediaCompression",
        "PATCH",
        "/space/media-compression",
        root,
        json!({"enabled": true, "metadata": "remove_all"}),
    )
    .await;
    smaller_files(c, root).await;
}

async fn smaller_files(c: &mut Contract, root: &str) {
    let page = "/space/storage/smaller";
    let (check, start) = (format!("{page}/check"), format!("{page}/start"));
    let scope = json!({"scope": "all"});
    c.json("checkSmallerFiles", "POST", &check, root, scope)
        .await;
    // Starting is refused until the check is over.
    let mut turn = json!(0);
    for _ in 0..100 {
        let said = c.get("getSmallerFiles", page, root).await;
        turn = said["turn"].clone();
        if said["state"] != "checking" {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(200)).await;
    }
    let turn = json!({ "turn": turn });
    c.json("startSmallerFiles", "POST", &start, root, turn)
        .await;
}
