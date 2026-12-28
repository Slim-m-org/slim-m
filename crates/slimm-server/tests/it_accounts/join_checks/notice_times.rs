// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When those who let people in are told that somebody waits.

use serde_json::json;
use slimm_server::store::NOTICE_EVERY_MS;

use super::{From, Person, Space, space};

const GATHER_MS: i64 = 30 * 1000;

/// Somebody who waits since `since` for what the columns `due` say.
async fn waits(space: &Space, name: &str, since: i64, due: &'static str) -> Person {
    let person = space.join(name, From::default()).await;
    let sql = format!(
        "UPDATE pending_members SET approval_due = 0, since = ? WHERE user_id = ?;
         UPDATE pending_members SET {due} = 1 WHERE user_id = ?"
    );
    let id: uuid::Uuid = person.id.parse().unwrap();
    sqlx::query(sqlx::AssertSqlSafe(sql))
        .bind(since)
        .bind(id)
        .bind(id)
        .execute(&space.pool)
        .await
        .unwrap();
    person
}

async fn asking(prefix: &str) -> Space {
    let space = space(prefix).await;
    space.checks(json!({"approval": true})).await;
    space
}

#[tokio::test]
async fn an_approval_is_told_soon_and_a_step_of_their_own_later() {
    let space = asking("notice-soon").await;
    let store = &space.store;
    assert_eq!(store.next_join_notice_at(9).await.unwrap(), None);
    assert_eq!(store.claim_join_notice(9).await.unwrap(), None);

    waits(&space, "links", 1_000, "link_due").await;
    let later = 1_000 + NOTICE_EVERY_MS + GATHER_MS;
    assert_eq!(store.next_join_notice_at(9).await.unwrap(), Some(later));
    waits(&space, "mails", 900, "email_due").await;
    let later = 900 + NOTICE_EVERY_MS + GATHER_MS;
    assert_eq!(store.next_join_notice_at(9).await.unwrap(), Some(later));
    waits(&space, "back", 2_000, "returning_due").await;
    let soon = 2_000 + GATHER_MS;
    assert_eq!(store.next_join_notice_at(9).await.unwrap(), Some(soon));

    assert_eq!(store.claim_join_notice(soon - 1).await.unwrap(), None);
    // The other two may still get in by themselves.
    assert_eq!(store.claim_join_notice(soon).await.unwrap(), Some(1));
    assert_eq!(store.claim_join_notice(soon).await.unwrap(), None);
    let next = 2_000 + NOTICE_EVERY_MS + GATHER_MS;
    let now = soon + 1;
    assert_eq!(store.next_join_notice_at(now).await.unwrap(), Some(next));
    assert_eq!(store.claim_join_notice(next).await.unwrap(), Some(3));
    assert_eq!(store.next_join_notice_at(next).await.unwrap(), None);
}

#[tokio::test]
async fn somebody_banned_or_waiting_for_the_rules_alone_is_not_told_of() {
    let space = asking("notice-none").await;
    let banned = space.join("banned", From::default()).await;
    space.ban(&banned).await;
    waits(&space, "reads", 1_000, "rules_due").await;
    let next = space.store.next_join_notice_at(i64::MAX).await.unwrap();
    assert_eq!(next, None);
}

#[tokio::test]
async fn a_clock_that_was_ahead_silences_nothing() {
    let space = asking("notice-clock").await;
    waits(&space, "ada", 1_000, "approval_due").await;
    let ahead = 1_000_000_000;
    assert_eq!(space.store.claim_join_notice(ahead).await.unwrap(), Some(1));
    waits(&space, "bo", 2_000, "approval_due").await;
    let next = space.store.next_join_notice_at(3_000).await.unwrap();
    assert!(next.is_some_and(|next| next < 100_000), "{next:?}");
}
