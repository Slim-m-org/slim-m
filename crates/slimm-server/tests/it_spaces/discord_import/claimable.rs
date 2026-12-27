// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every member is told about whether there is an old account to claim, and from where.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;

use super::api::ask;
use super::claims::{busiest, links};
use super::world::Side;

async fn claimable_from(side: &Side, token: &str) -> Value {
    let route = ("GET", "/me/claim-request");
    let (status, mine) = ask(side, token, route, Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{mine}");
    mine["claimable_from"].clone()
}

#[tokio::test(flavor = "multi_thread")]
async fn members_learn_whether_anybody_copied_is_still_to_be_claimed() {
    let spec = Spec {
        messages: 1500,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new("import-claimable", spec).await;
    let store = &side.state.store;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    let token = store.open_session(robin, "cli").await.unwrap().access_token;
    assert_eq!(claimable_from(&side, &token).await, json!([]));

    side.with_keeper().await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    assert_eq!(claimable_from(&side, &token).await, json!(["discord"]));

    let (discord, person, _) = busiest(&side).await;
    sqlx::query("UPDATE imported_people SET is_banned = 1 WHERE user_id != ?")
        .bind(person)
        .execute(&side.pool)
        .await
        .unwrap();
    assert_eq!(claimable_from(&side, &token).await, json!(["discord"]));

    links(&side, robin, discord).await;
    assert_eq!(
        claimable_from(&side, &token).await,
        json!([]),
        "the last one was claimed, and bots and banned people are nobody to claim"
    );
}
