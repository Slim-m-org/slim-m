// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an administrator has in front of them when they answer "This was me".

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::UserId;

use super::api::ask;
use super::claim_codes::Desk;
use super::claim_requests::requests_in;
use crate::support::overwrite_harness::KNOWN_PASSWORD;

async fn list(desk: &Desk, by: &str, path: &str) -> Value {
    let (status, list) = ask(&desk.side, by, ("GET", path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{list}");
    list
}

/// Everybody who can be asked for.
async fn people(desk: &Desk) -> Vec<UserId> {
    sqlx::query_scalar(
        "SELECT user_id FROM imported_people
          WHERE is_bot = 0 AND is_webhook = 0 AND is_banned = 0 ORDER BY user_id",
    )
    .fetch_all(&desk.side.pool)
    .await
    .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_administrator_reads_the_names_from_there_also_while_they_are_hidden() {
    let desk = Desk::new("ask-hidden").await;
    let (name, username): (String, String) =
        sqlx::query_as("SELECT display_name, username FROM imported_people WHERE user_id = ?")
            .bind(desk.person)
            .fetch_one(&desk.side.pool)
            .await
            .unwrap();
    let hide = ("PUT", "/discord-import/names");
    let (status, _) = ask(&desk.side, &desk.owner, hide, json!({ "shown": false })).await;
    assert!(status.is_success());
    let (_, token) = desk.member("robin").await;
    let (status, mine) = desk.asks(&token, desk.person).await;
    assert_eq!(status, StatusCode::OK);
    assert!(!mine.to_string().contains(&name), "not for the member");
    let waiting = desk.waiting().await;
    assert_eq!(waiting[0]["person"]["display_name"], json!(name));
    assert_eq!(waiting[0]["person"]["username"], json!(username));
    assert_eq!(waiting[0]["member"]["username"], "robin");
}

#[tokio::test(flavor = "multi_thread")]
async fn many_requests_for_one_person_take_one_place_in_the_list() {
    let desk = Desk::new("ask-crowd").await;
    let everybody = people(&desk).await;
    for n in 0..104 {
        let (_, token) = desk.member(&format!("crowd{n}")).await;
        assert_eq!(desk.asks(&token, desk.person).await.0, StatusCode::OK);
    }
    let other = everybody.iter().find(|one| **one != desk.person).unwrap();
    let (_, late) = desk.member("late").await;
    assert_eq!(desk.asks(&late, *other).await.0, StatusCode::OK);

    let shown = list(&desk, &desk.owner, "/claim-requests").await;
    let groups = shown["people"].as_array().unwrap();
    assert_eq!(groups.len(), 2);
    assert_eq!(
        (&groups[0]["waiting"], &shown["next"]),
        (&json!(104), &Value::Null)
    );
    assert_eq!(groups[0]["requests"].as_array().unwrap().len(), 3);
    assert_eq!(groups[1]["requests"][0]["member"]["username"], "late");
    assert_eq!(groups[1]["next"], Value::Null);

    let mut seen = requests_in(&shown).len() - 1;
    let mut next = groups[0]["next"].clone();
    while let Some(after) = next.as_str() {
        let path = format!("/claim-requests/people/{}?after={after}", desk.person);
        let part = list(&desk, &desk.owner, &path).await;
        seen += part["requests"].as_array().unwrap().len();
        next = part["next"].clone();
    }
    assert_eq!(seen, 104);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_list_of_people_goes_on_until_everybody_was_shown() {
    let desk = Desk::new("ask-parts").await;
    let everybody: Vec<_> = people(&desk).await.into_iter().take(30).collect();
    assert_eq!(everybody.len(), 30);
    for (n, person) in everybody.iter().enumerate() {
        let (_, token) = desk.member(&format!("asker{n}")).await;
        assert_eq!(desk.asks(&token, *person).await.0, StatusCode::OK);
    }
    let (mut seen, mut path) = (Vec::new(), "/claim-requests".to_owned());
    loop {
        let part = list(&desk, &desk.owner, &path).await;
        let ids = part["people"].as_array().unwrap().iter();
        seen.extend(ids.map(|group| group["person"]["user_id"].as_str().unwrap().to_owned()));
        let Some(after) = part["next"].as_str() else {
            break;
        };
        path = format!("/claim-requests?after={after}");
    }
    let expected: Vec<_> = everybody.iter().map(ToString::to_string).collect();
    assert_eq!(seen, expected, "each once, the oldest request first");
    let (_, token) = desk.member("robin").await;
    let person = format!("/claim-requests/people/{}", everybody[0]);
    let (status, _) = ask(&desk.side, &token, ("GET", &person), Value::Null).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_administrators_own_request_is_for_another_one() {
    let desk = Desk::new("ask-own").await;
    let (_, second) = desk.administrator("second", 400).await;
    assert_eq!(desk.asks(&second, desk.person).await.0, StatusCode::OK);
    let shown = list(&desk, &second, "/claim-requests").await;
    let request = requests_in(&shown).remove(0);
    assert_eq!(request["needs"], "another_administrator");
    let path = format!("/claim-requests/{}/answer", request["id"].as_str().unwrap());
    let with_password = json!({ "accept": true, "password": KNOWN_PASSWORD });
    let (status, why) = ask(&desk.side, &second, ("POST", &path), with_password).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert!(
        why["error"]
            .as_str()
            .unwrap()
            .contains("another administrator"),
        "{why}"
    );
    assert_eq!(desk.waiting().await[0]["needs"], Value::Null);
    let (status, _) = desk.answers(&desk.owner, &request, true).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_only_administrator_says_yes_to_themselves_with_their_password() {
    let desk = Desk::new("ask-alone").await;
    assert_eq!(desk.asks(&desk.owner, desk.person).await.0, StatusCode::OK);
    let request = desk.waiting().await.remove(0);
    assert_eq!(request["needs"], "password");
    let (status, _) = desk.answers(&desk.owner, &request, true).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let path = format!("/claim-requests/{}/answer", request["id"].as_str().unwrap());
    let answers = async |password: &str| {
        let body = json!({ "accept": true, "password": password });
        ask(&desk.side, &desk.owner, ("POST", &path), body).await.0
    };
    assert_eq!(answers("not it").await, StatusCode::FORBIDDEN);
    assert_eq!(desk.state_of(&desk.owner).await, "waiting");
    assert_eq!(answers(KNOWN_PASSWORD).await, StatusCode::OK);
    assert_eq!(desk.state_of(&desk.owner).await, "accepted");
}
