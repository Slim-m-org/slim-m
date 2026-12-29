// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A custom emoji's reactions kept under its `:name:` and under its id are one reaction.

use serde_json::{Value, json};
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{app, call_as, general_channel_id, json_body, register_account};

#[tokio::test]
async fn one_person_under_both_keys_counts_once_and_takes_both_back() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-two-spellings").await;
    let admin = register_account(&store, "admin").await;
    let channel = general_channel_id(&store).await;
    let app = app(store.clone());
    let token = admin.token.as_str();

    let mut asked = support::app::request("POST", "/emoji?name=party", Some(token), None);
    *asked.body_mut() = support::images::small_png().into();
    let made = json_body(app.clone().oneshot(asked).await.unwrap()).await;
    let id = made["id"].as_str().unwrap().to_owned();

    let message = Uuid::now_v7();
    let messages = format!("/channels/{channel}/messages");
    let said = json!({"id": message, "content": "hi"});
    call_as(&app, "POST", &messages, token, Some(said)).await;
    let mine = format!("/messages/{message}/reactions/%3Aparty%3A");
    call_as(&app, "PUT", &mine, token, None::<Value>).await;
    // As a press on a copied chip stored it before.
    let by_id = "INSERT INTO reactions (message_id, user_id, emoji, created_at)
                 SELECT message_id, user_id, ?, created_at + 1 FROM reactions WHERE message_id = ?";
    let kept = sqlx::query(by_id).bind(&id).bind(message);
    assert_eq!(kept.execute(&pool).await.unwrap().rows_affected(), 1);

    let (_, page) = call_as(&app, "GET", &messages, token, None::<Value>).await;
    let shown = json!([{"emoji": ":party:", "count": 1, "reacted": true}]);
    assert_eq!(page[0]["reactions"], shown);
    let (_, who) = call_as(&app, "GET", &mine, token, None::<Value>).await;
    assert_eq!(who["users"].as_array().unwrap().len(), 1, "{who}");

    call_as(&app, "DELETE", &mine, token, None::<Value>).await;
    let left = sqlx::query_scalar::<_, i64>("SELECT COUNT(*) FROM reactions");
    assert_eq!(left.fetch_one(&pool).await.unwrap(), 0);
}
