// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How many codes go out, to whom and from where, and when mail counts as failing.

use std::net::SocketAddr;

use axum::extract::ConnectInfo;
use axum::http::StatusCode;
use serde_json::json;
use tower::ServiceExt as _;

use super::email::{ask, later, mailing, mailing_as};
use super::{From, Person, Space};
use crate::support::app;
use crate::support::wait::wait_for;

/// [`ask`] from a public address.
async fn ask_from(space: &Space, person: &Person, from: &str, address: &str) -> StatusCode {
    let body = Some(json!({"address": address}));
    let mut request = app::request("POST", "/join/email", Some(&person.token), body);
    let peer = SocketAddr::new(from.parse().unwrap(), 4000);
    request.extensions_mut().insert(ConnectInfo(peer));
    let response = space.app.clone().oneshot(request).await.unwrap();
    response.status()
}

/// Accounts that never went through the sign-up limits of one address.
async fn crowd(space: &Space, count: usize) -> Vec<Person> {
    let mut people = Vec::new();
    for n in 0..count {
        let address = format!("9.9.{n}.9");
        let from = From {
            address: Some(&address),
            ..From::default()
        };
        people.push(space.join(&format!("crowd{n}"), from).await);
    }
    people
}

async fn sent_to(space: &Space, name: &str) -> i64 {
    let key = "SELECT COUNT(*) FROM join_mails m JOIN users u ON u.id = m.user_id
                WHERE m.is_sent = 1 AND u.username = ?";
    sqlx::query_scalar(key)
        .bind(name)
        .fetch_one(&space.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn nobody_can_flood_a_stranger_with_mails() {
    let (space, mails) = mailing("mail-flood").await;
    let robin = space.join("robin", From::default()).await;
    assert_eq!(
        ask(&space, &robin, "victim@example.org").await.0,
        StatusCode::ACCEPTED
    );
    let (status, body) = ask(&space, &robin, "victim@example.org").await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
    assert!(
        body["retry_after_seconds"].as_i64().unwrap() <= 60,
        "{body}"
    );

    for name in ["a", "b", "c", "d"] {
        let other = space.join(name, From::default()).await;
        let address = format!("victim+{name}@EXAMPLE.org");
        let (status, body) = ask(&space, &other, &address).await;
        assert_eq!(
            status,
            StatusCode::ACCEPTED,
            "the limit is not told: {body}"
        );
        assert_eq!(space.status(&other).await["email"]["code_sent"], true);
    }
    let stop = space.join("stop", From::default()).await;
    ask(&space, &stop, "somebody.else@example.org").await;
    wait_for("the last mail", || async {
        let mails = mails.lock().unwrap();
        mails
            .iter()
            .any(|(to, _)| to.contains("somebody.else"))
            .then_some(())
    })
    .await;
    let sent = mails
        .lock()
        .unwrap()
        .iter()
        .filter(|(to, _)| to.contains("victim"))
        .count();
    assert_eq!(sent, 3);
}

#[tokio::test]
async fn one_network_cannot_use_up_the_mails_of_an_address() {
    let (space, _mails) = mailing("mail-network-address").await;
    let people = crowd(&space, 5).await;
    for person in &people[..4] {
        let status = ask_from(&space, person, "8.8.4.4", "victim@example.org").await;
        assert_eq!(status, StatusCode::ACCEPTED);
    }
    assert_eq!(sent_to(&space, "crowd3").await, 0, "three from one network");
    ask_from(&space, &people[4], "8.8.8.8", "victim@example.org").await;
    assert_eq!(
        sent_to(&space, "crowd4").await,
        1,
        "its own person still can"
    );
}

#[tokio::test]
async fn one_network_cannot_use_up_the_hour_of_the_server() {
    let (space, _mails) = mailing("mail-network-hour").await;
    let people = crowd(&space, 23).await;
    for (n, person) in people[..20].iter().enumerate() {
        // One tunnel, and another /64 of it for each.
        let from = format!("2606:4700:7:{n:x}::1");
        let status = ask_from(&space, person, &from, &format!("a{n}@example.org")).await;
        assert_eq!(status, StatusCode::ACCEPTED, "{n}");
    }
    let last = "last@example.org";
    assert_eq!(
        ask_from(&space, &people[20], "2606:4700:7:99::1", last).await,
        StatusCode::TOO_MANY_REQUESTS
    );
    assert_eq!(
        ask_from(&space, &people[21], "2606:4700:8:99::1", last).await,
        StatusCode::ACCEPTED
    );
    later(&space, 60 * 60 * 1000).await;
    assert_eq!(
        ask_from(&space, &people[22], "2606:4700:7:98::1", "new@example.org").await,
        StatusCode::ACCEPTED
    );
}

#[tokio::test]
async fn a_refused_recipient_does_not_say_that_mail_is_broken() {
    let (space, _mails) = mailing("mail-refused").await;
    let people = crowd(&space, 7).await;
    let failing = async || space.checks(json!({})).await["email_failing"].clone();
    for (n, person) in people[..4].iter().enumerate() {
        ask(&space, person, &format!("nobody{n}@example.org")).await;
    }
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    assert_eq!(failing().await, false);
    ask(&space, &people[4], "nobody9@example.org").await;
    wait_for("the fifth refusal", || async {
        (failing().await == true).then_some(())
    })
    .await;
    ask(&space, &people[5], "somebody@example.org").await;
    wait_for("a mail that went out", || async {
        (failing().await == false).then_some(())
    })
    .await;
}

#[tokio::test]
async fn a_mail_server_that_refuses_everything_shows_at_once() {
    let (space, _mails) = mailing_as("mail-broken", "broken@example.org").await;
    let people = crowd(&space, 1).await;
    ask(&space, &people[0], "somebody@example.org").await;
    wait_for("the failure", || async {
        (space.checks(json!({})).await["email_failing"] == true).then_some(())
    })
    .await;
}

#[tokio::test]
async fn one_account_gets_three_codes_an_hour_and_six_a_day() {
    let (space, _mails) = mailing("mail-account").await;
    let robin = space.join("robin", From::default()).await;
    let hour = 60 * 60 * 1000;
    let mut sent = 0;
    for wait in [0, 61_000, 61_000, hour, 61_000, 61_000] {
        later(&space, wait).await;
        let address = format!("robin{sent}@example.org");
        assert_eq!(
            ask(&space, &robin, &address).await.0,
            StatusCode::ACCEPTED,
            "{sent}"
        );
        sent += 1;
        if sent == 3 {
            later(&space, 61_000).await;
            let (status, _) = ask(&space, &robin, "more@example.org").await;
            assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "three an hour");
        }
    }
    later(&space, hour).await;
    let (status, _) = ask(&space, &robin, "more@example.org").await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "six a day");
}
