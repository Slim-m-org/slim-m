// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A moderator moves somebody whose app cannot take part in the call they are moved to.

use serde_json::json;

use super::*;

/// Moves somebody who sits in the lounge with `app` into the encrypted channel.
async fn moved(name: &str, app: &str) -> (World, UserId, StatusCode, StatusCode) {
    let (w, lounge, encrypted) = encrypted_afk(name).await;
    let who = seat(&w, lounge, Instant::now()).await;
    w.recorder.seat_in(&room_for_channel(encrypted), &[]);
    assert_eq!(token(&w, who, lounge, app).await, StatusCode::OK);

    let root = w.store.open_session(w.root, "cli").await.unwrap();
    let path = format!("/channels/{lounge}/voice/participants/{who}/move");
    let to = json!({ "to_channel_id": encrypted.to_string() });
    let asked = request("POST", &path, &root.access_token, Some(to));
    let answer = w.router.clone().oneshot(asked).await.unwrap().status();
    let joins = token(&w, who, encrypted, app).await;
    (w, who, answer, joins)
}

#[tokio::test]
async fn nobody_is_moved_into_a_call_their_app_cannot_join() {
    let (w, _, answer, joins) = moved("move-old-app", OLD_APP).await;
    assert_eq!(joins, StatusCode::CONFLICT);
    assert_eq!(
        (removed_identities(&w), answer),
        (vec![], StatusCode::CONFLICT),
        "they were put out of their call and may not join the other"
    );
}

#[tokio::test]
async fn somebody_with_a_new_app_is_moved() {
    let (w, who, answer, joins) = moved("move-new-app", NEW_APP).await;
    assert_eq!(answer, StatusCode::NO_CONTENT);
    assert_eq!(removed_identities(&w), vec![who.to_string()]);
    assert_eq!(joins, StatusCode::OK);
}
