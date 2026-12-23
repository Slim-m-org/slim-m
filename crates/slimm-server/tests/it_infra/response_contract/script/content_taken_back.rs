// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The calls that undo what `content.rs` did to a message: unpinning, reactions off, deletions.

use serde_json::json;
use uuid::Uuid;

use super::{THUMBS_UP, text};
use crate::response_contract::world::Contract;

/// `messages` is the address of the channel's messages, `message` the one that was pinned.
pub(super) async fn taking_back(c: &mut Contract, root: &str, messages: &str, message: &str) {
    c.bare(
        "unpinMessage",
        "DELETE",
        &format!("{messages}/{message}/pin"),
        root,
    )
    .await;
    c.bare(
        "removeReaction",
        "DELETE",
        &format!("/messages/{message}/reactions/{THUMBS_UP}"),
        root,
    )
    .await;
    c.bare(
        "clearReactions",
        "DELETE",
        &format!("/messages/{message}/reactions?emoji={THUMBS_UP}"),
        root,
    )
    .await;

    let doomed = c
        .json(
            "sendMessage",
            "POST",
            messages,
            root,
            json!({ "id": Uuid::now_v7().to_string(), "content": "delete me" }),
        )
        .await;
    c.bare(
        "deleteMessage",
        "DELETE",
        &format!("{messages}/{}", text(&doomed, "id")),
        root,
    )
    .await;

    // Two at once, so the bulk path is driven with more than one id.
    let mut doomed_ids = Vec::new();
    for _ in 0..2 {
        let body = json!({ "id": Uuid::now_v7().to_string(), "content": "delete us" });
        let sent = c.json("sendMessage", "POST", messages, root, body).await;
        doomed_ids.push(text(&sent, "id").to_owned());
    }
    let bulk = format!("{messages}/bulk-delete");
    let ids = json!({ "message_ids": doomed_ids });
    c.json("bulkDeleteMessages", "POST", &bulk, root, ids).await;
}
