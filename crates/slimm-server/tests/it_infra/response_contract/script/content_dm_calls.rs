// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `ringDmCall`/`declineDmCallRing` calls for `content.rs`'s own DM channel,
//! a sibling module rather than folded into `content.rs` (already near the
//! line budget) or `script.rs` itself.
//!
//! Both routes answer without ever reaching a real SFU (starting a ring only
//! records in-memory state and publishes; declining evicts a participant only
//! if one was actually joined, which nothing here does), so - unlike
//! `listVoiceRoster` and `kickVoiceParticipant` in `main.rs`'s own
//! `UNCOVERED` - there is no reason either belongs on that list.

use serde_json::json;

use crate::response_contract::world::Contract;
use crate::support::call_cards::{card, sealed};

/// Root begins an encrypted call, brings a card and sends a key to nobody in particular.
async fn encrypted_call_calls(c: &mut Contract, root: &str, dm: &str) {
    let me = c.get("getMe", "/me", root).await;
    let uri = |rest: &str| format!("/channels/{dm}/voice/{rest}");
    let mode = uri("encryption");
    c.bare("getCallEncryption", "GET", &mode, root).await;
    let token = uri("token?encryption=1");
    let joined = c.bare("mintVoiceToken", "POST", &token, root).await;
    let call = joined["call"]["call_id"].as_str().unwrap();
    let (card, id) = card(call, dm, me["id"].as_str().unwrap(), 9);
    let body = json!({ "card": card });
    c.json("putCallCard", "PUT", &uri("card"), root, body).await;
    let keys = json!([{ "to_card": "ab".repeat(32), "sealed": sealed(1) }]);
    let body = json!({ "card_id": id, "number": 1, "keys": keys });
    c.json("sendCallKeys", "POST", &uri("keys"), root, body)
        .await;
    let read = uri(&format!("keys?card_id={id}"));
    c.bare("getCallKeys", "GET", &read, root).await;
    let body = json!({ "card_id": id, "from_cards": ["ab".repeat(32)] });
    c.json("wantCallKeys", "POST", &uri("keys/wanted"), root, body)
        .await;
    let beat = uri(&format!("heartbeat?card_id={id}"));
    c.bare("sendVoiceHeartbeat", "POST", &beat, root).await;
}

/// Root rings bob, then bob declines it - covering both routes' real
/// response shapes in the one exchange a DM call actually needs.
pub(super) async fn dm_call_ring_calls(
    c: &mut Contract,
    root: &str,
    bob_token: &str,
    dm_channel: &str,
) {
    encrypted_call_calls(c, root, dm_channel).await;
    // A ring only goes out once its caller is in the call.
    c.bare(
        "sendVoiceHeartbeat",
        "POST",
        &format!("/channels/{dm_channel}/voice/heartbeat"),
        root,
    )
    .await;
    c.bare(
        "ringDmCall",
        "POST",
        &format!("/channels/{dm_channel}/voice/ring"),
        root,
    )
    .await;
    c.bare(
        "listIncomingDmCallRings",
        "GET",
        "/voice/rings/incoming",
        bob_token,
    )
    .await;
    c.bare(
        "declineDmCallRing",
        "POST",
        &format!("/channels/{dm_channel}/voice/ring/decline"),
        bob_token,
    )
    .await;
}
