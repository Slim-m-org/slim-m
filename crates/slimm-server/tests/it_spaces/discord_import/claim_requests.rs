// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "This was me": members ask for a copied account and administrators answer.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::discord::import;
use slimm_server::hub::Event;
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;

use super::api::ask;
use super::claim_codes::Desk;
use super::claims::{busiest, links, number, until, written_by};

const MINE: &str = "/me/claim-request";

/// Every request of a list, each with the `person` it is for.
pub fn requests_in(list: &Value) -> Vec<Value> {
    let mut all = Vec::new();
    for group in list["people"].as_array().unwrap() {
        for request in group["requests"].as_array().unwrap() {
            let mut request = request.clone();
            request["person"] = group["person"].clone();
            all.push(request);
        }
    }
    all
}

impl Desk {
    pub(super) async fn asks(&self, token: &str, person: UserId) -> (StatusCode, Value) {
        let body = json!({ "person_id": person.to_string() });
        ask(&self.side, token, ("POST", MINE), body).await
    }

    pub(super) async fn state_of(&self, token: &str) -> Value {
        let (status, mine) = ask(&self.side, token, ("GET", MINE), Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{mine}");
        mine["request"]["state"].clone()
    }

    async fn takes_back(&self, token: &str) {
        let (status, _) = ask(&self.side, token, ("DELETE", MINE), Value::Null).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }

    pub(super) async fn waiting(&self) -> Vec<Value> {
        let list = ("GET", "/claim-requests");
        let (status, list) = ask(&self.side, &self.owner, list, Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{list}");
        requests_in(&list)
    }

    pub(super) async fn answers(
        &self,
        by: &str,
        request: &Value,
        accept: bool,
    ) -> (StatusCode, Value) {
        let path = format!("/claim-requests/{}/answer", request["id"].as_str().unwrap());
        ask(&self.side, by, ("POST", &path), json!({ "accept": accept })).await
    }

    /// What the alert about requests says to the owner, if there is one.
    async fn alert(&self, token: &str) -> Option<String> {
        let list = ("GET", "/space/alerts");
        let (status, list) = ask(&self.side, token, list, Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{list}");
        let mut alerts = list["alerts"].as_array().unwrap().iter();
        let alert = alerts.find(|alert| alert["kind"] == "claim_requests")?;
        Some(alert["detail"].as_str().unwrap().to_owned())
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_yes_makes_the_member_who_they_were_and_ends_the_other_requests() {
    let desk = Desk::new("import-ask").await;
    let side = &desk.side;
    let (robin, robins) = desk.member("robin").await;
    let (_, sams) = desk.member("sam").await;
    for token in [&robins, &sams, &robins] {
        let (status, mine) = desk.asks(token, desk.person).await;
        assert_eq!(status, StatusCode::OK, "{mine}");
        assert_eq!(mine["request"]["state"], "waiting");
        assert_eq!(mine["request"]["person_id"], json!(desk.person.to_string()));
    }
    assert_eq!(written_by(side, robin).await, 0, "asking changes nothing");

    let waiting = desk.waiting().await;
    assert_eq!(
        waiting.len(),
        2,
        "both ask for the same person: {waiting:?}"
    );
    assert_eq!(waiting[0]["member"]["user_id"], json!(robin.to_string()));
    assert!(waiting[0]["member"]["created_at"].as_i64().unwrap() > 0);
    assert_eq!(waiting[0]["person"]["messages"], json!(desk.messages));
    let told = desk.alert(&desk.owner).await.unwrap();
    assert!(told.starts_with("2 members ask"), "{told}");
    assert!(!told.contains("robin"), "{told}");

    let (status, done) = desk.answers(&desk.owner, &waiting[0], true).await;
    assert_eq!(status, StatusCode::OK, "{done}");
    until(async || written_by(side, robin).await == desk.messages).await;
    assert_eq!(number(side, robin).await, desk.discord);
    assert_eq!(desk.state_of(&robins).await, "accepted");
    assert_eq!(desk.state_of(&sams).await, "gone");
    assert!(desk.waiting().await.is_empty());
    assert_eq!(desk.alert(&desk.owner).await, None);
    let again = desk.answers(&desk.owner, &waiting[1], true).await;
    assert_eq!(again.0, StatusCode::NOT_FOUND);
    desk.takes_back(&robins).await;
    assert_eq!(desk.state_of(&robins).await, Value::Null);

    let history = ("GET", "/reports/history?limit=60");
    let (_, log) = ask(side, &desk.owner, history, Value::Null).await;
    for (action, actor) in [
        ("claim_request_accept", side.admin),
        ("discord_claim", robin),
    ] {
        let mut entries = log.as_array().unwrap().iter();
        assert!(
            entries.any(|e| e["action"] == action
                && e["subject_id"] == json!(desk.person.to_string())
                && e["actor_id"] == json!(actor.to_string())),
            "{action}: {log}"
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_no_and_a_request_taken_back_leave_everything_as_it_was() {
    let desk = Desk::new("import-ask-no").await;
    let side = &desk.side;
    let (robin, token) = desk.member("robin").await;
    assert_eq!(desk.asks(&token, desk.person).await.0, StatusCode::OK);
    let other: UserId = sqlx::query_scalar(
        "SELECT user_id FROM imported_people
          WHERE is_bot = 0 AND is_webhook = 0 AND is_banned = 0 AND user_id != ? LIMIT 1",
    )
    .bind(desk.person)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let (status, _) = desk.asks(&token, other).await;
    assert_eq!(status, StatusCode::CONFLICT, "one at a time");
    let first = desk.waiting().await.remove(0);
    let mut events = side.state.hub.subscribe();
    let (status, _) = desk.answers(&desk.owner, &first, false).await;
    assert_eq!(status, StatusCode::OK);
    assert!(
        std::iter::from_fn(|| events.try_recv().ok())
            .any(|event| matches!(event, Event::ProfileChanged(id) if id == robin)),
        "the member's app hears of the no"
    );
    assert_eq!(desk.state_of(&token).await, "declined");
    assert_eq!(
        desk.answers(&desk.owner, &first, true).await.0,
        StatusCode::NOT_FOUND,
        "a no stands"
    );

    assert_eq!(desk.asks(&token, other).await.0, StatusCode::OK);
    let second = desk.waiting().await.remove(0);
    desk.takes_back(&token).await;
    assert_eq!(desk.state_of(&token).await, Value::Null);
    assert_eq!(desk.alert(&desk.owner).await, None);
    let (status, _) = desk.answers(&desk.owner, &second, true).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    assert_eq!(desk.asks(&token, desk.person).await.0, StatusCode::OK);
    desk.takes_back(&token).await;
    let (status, refused) = desk.asks(&token, desk.person).await;
    assert_eq!(
        status,
        StatusCode::CONFLICT,
        "the fourth of a day: {refused}"
    );
    sqlx::query("UPDATE imported_claim_requests SET created_at = created_at - 86400001")
        .execute(&side.pool)
        .await
        .unwrap();
    assert_eq!(desk.asks(&token, desk.person).await.0, StatusCode::OK);
    assert_eq!(written_by(side, robin).await, 0);
    assert_eq!(written_by(side, desk.person).await, desk.messages);
}

#[tokio::test(flavor = "multi_thread")]
async fn one_answer_for_everybody_who_cannot_be_claimed() {
    let desk = Desk::new("import-ask-whom").await;
    let side = &desk.side;
    let of = async |sql| {
        let found = sqlx::query_scalar::<_, UserId>(sql).fetch_one(&side.pool);
        found.await.unwrap()
    };
    let bot = of("SELECT user_id FROM imported_people WHERE is_bot = 1 LIMIT 1").await;
    let banned = of("SELECT user_id FROM imported_people WHERE is_banned = 1 LIMIT 1").await;
    let robin = side.state.store.create_user("robin", "Robin").await;
    links(side, robin.unwrap().id, desk.discord).await;
    let (_, erased, _) = busiest(side).await;
    assert!(import::erase(&side.state, erased).await.unwrap());
    let nobody = UserId(uuid::Uuid::now_v7());
    let (_, token) = desk.member("sam").await;
    let unknown = desk.asks(&token, nobody).await;
    assert_eq!(unknown.0, StatusCode::NOT_FOUND);
    for person in [bot, banned, desk.person, erased, side.admin] {
        assert_eq!(desk.asks(&token, person).await, unknown);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_checks_are_made_again_when_the_answer_comes() {
    let desk = Desk::new("import-ask-late").await;
    let side = &desk.side;
    let (robin, robins) = desk.member("robin").await;
    let (_, sams) = desk.member("sam").await;
    assert_eq!(desk.asks(&robins, desk.person).await.0, StatusCode::OK);
    let (_, second, _) = {
        let hidden = "UPDATE imported_people SET is_banned = 1 WHERE user_id = ?";
        desk.run(hidden, desk.person).await;
        busiest(side).await
    };
    assert_eq!(desk.asks(&sams, second).await.0, StatusCode::OK);
    let waiting = desk.waiting().await;
    // Banned there since they were asked for.
    let (status, _) = desk.answers(&desk.owner, &waiting[0], true).await;
    assert_eq!(status, StatusCode::CONFLICT);
    let back = "UPDATE imported_people SET is_banned = 0 WHERE user_id = ?";
    desk.run(back, desk.person).await;
    // Another account from there since.
    links(side, robin, 4_242).await;
    let (status, _) = desk.answers(&desk.owner, &waiting[0], true).await;
    assert_eq!(status, StatusCode::CONFLICT);
    // A member who left takes the request along, and an erased person ends theirs.
    side.state.store.delete_account(robin).await.unwrap();
    assert!(import::erase(&side.state, second).await.unwrap());
    assert!(desk.waiting().await.is_empty());
    assert_eq!(desk.state_of(&sams).await, "gone");
    assert_eq!(written_by(side, desk.person).await, desk.messages);
}

#[tokio::test(flavor = "multi_thread")]
async fn only_administrators_see_requests_and_a_yes_needs_the_rank_of_a_code() {
    let desk = Desk::new("import-ask-rights").await;
    let side = &desk.side;
    let store = &side.state.store;
    let (_, token) = desk.member("robin").await;
    assert_eq!(desk.asks(&token, desk.person).await.0, StatusCode::OK);
    let request = desk.waiting().await.remove(0);

    let (keeper, keepers) = desk.member("keeper").await;
    let rights = Permissions::ALL.remove(Permissions::ADMINISTRATOR);
    let role = store.create_role("keeper", rights, false).await.unwrap();
    store.assign_role(keeper, role).await.unwrap();
    assert_eq!(desk.alert(&keepers).await, None);
    for by in [&token, &keepers] {
        let list = ("GET", "/claim-requests");
        let (status, _) = ask(side, by, list, Value::Null).await;
        assert_eq!(status, StatusCode::FORBIDDEN);
        for accept in [true, false] {
            let (status, _) = desk.answers(by, &request, accept).await;
            assert_eq!(status, StatusCode::FORBIDDEN);
        }
    }

    // The copied person's roles are above this administrator.
    sqlx::query("UPDATE roles SET position = 500 WHERE is_everyone = 0")
        .execute(&side.pool)
        .await
        .unwrap();
    let (_, low) = desk.administrator("low", 1).await;
    assert!(desk.alert(&low).await.is_some());
    let (status, refused) = desk.answers(&low, &request, true).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{refused}");
    assert_eq!(desk.state_of(&token).await, "waiting");
    assert_eq!(desk.answers(&low, &request, false).await.0, StatusCode::OK);
}
