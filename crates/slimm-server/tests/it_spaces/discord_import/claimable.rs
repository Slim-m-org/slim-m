// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every member is told about whether there is an old account to claim, and from where.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;

use super::api::ask;
use super::claims::{busiest, copied, links};
use super::world::Side;

async fn told(side: &Side, token: &str, what: &str) -> Value {
    let route = ("GET", "/me/claim-request");
    let (status, mine) = ask(side, token, route, Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{mine}");
    mine[what].clone()
}

async fn claimable_from(side: &Side, token: &str) -> Value {
    told(side, token, "claimable_from").await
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

#[tokio::test(flavor = "multi_thread")]
async fn members_learn_where_the_space_came_from_and_what_they_got_back() {
    let side = copied("import-old-place").await;
    let store = &side.state.store;
    let (discord, _, messages) = busiest(&side).await;
    let name: String = sqlx::query_scalar("SELECT guild_name FROM discord_imports")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert!(!name.is_empty());
    let mut tokens = Vec::new();
    for username in ["robin", "sam"] {
        let id = store.create_user(username, username).await.unwrap().id;
        let session = store.open_session(id, "cli").await.unwrap();
        tokens.push((id, session.access_token));
    }
    let place =
        |claimed: Value| json!([{ "service": "discord", "name": name, "claimed": claimed }]);
    let (robin, robins) = &tokens[0];
    let (sam, sams) = &tokens[1];
    assert_eq!(told(&side, robins, "copied_from").await, place(Value::Null));

    // The count stands at once, while the messages still move.
    links(&side, *robin, discord).await;
    let got = json!({ "messages": messages });
    assert_eq!(told(&side, robins, "copied_from").await, place(got));

    // An account that was not there brings nothing.
    links(&side, *sam, 7).await;
    assert_eq!(told(&side, sams, "copied_from").await, place(Value::Null));
}

#[tokio::test(flavor = "multi_thread")]
async fn who_linked_before_the_copy_is_somebody_from_there() {
    let spec = Spec {
        messages: 300,
        people: 10,
        ..Spec::default()
    };
    let side = Side::new("import-linked-first", spec).await;
    let store = &side.state.store;
    side.with_keeper().await;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    let token = store.open_session(robin, "cli").await.unwrap().access_token;
    assert_eq!(told(&side, &token, "copied_from").await, json!([]));
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.done().await;
    let (discord, person, _) = busiest(&side).await;
    // As the importer leaves it for somebody it knew: a member of that number and no claim.
    links(&side, robin, discord).await;
    sqlx::query("DELETE FROM imported_people_claims WHERE imported_id = ?")
        .bind(person)
        .execute(&side.pool)
        .await
        .unwrap();
    let places = told(&side, &token, "copied_from").await;
    assert_eq!(
        places[0]["claimed"],
        json!({ "messages": null }),
        "{places}"
    );
}
