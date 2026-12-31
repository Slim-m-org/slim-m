// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a ban still covers once the banned account is gone, and what a member erases themselves.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::discord::import::sweep;
use slimm_server::ids::UserId;

use super::claim_rules::{BOTH, Service, World};
use crate::support;
use support::app::call_as;
use support::overwrite_harness::KNOWN_PASSWORD;

#[derive(Debug, Clone, Copy)]
enum Gone {
    Swept,
    Deleted,
}

impl World {
    /// Neither a code nor a request brings `bob` the person.
    async fn bob_is_refused(&self) {
        let path = format!("/discord-import/people/{}/claim-code", self.person);
        let body = json!({ "password": KNOWN_PASSWORD });
        let (status, why) = call_as(&self.space.app, "POST", &path, &self.admin, Some(body)).await;
        assert_eq!(status, StatusCode::CONFLICT, "{why}");
        let ask = json!({ "person_id": self.person.to_string() });
        let path = "/me/claim-request";
        let (status, why) =
            call_as(&self.space.app, "POST", path, &self.space.bob, Some(ask)).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{why}");
    }

    async fn goes(&self, how: Gone) {
        match how {
            Gone::Swept => self.sweep_after_a_week().await,
            Gone::Deleted => {
                let path = format!("/members/{}/account", self.ada);
                let none = None::<Value>;
                let (status, why) =
                    call_as(&self.space.app, "DELETE", &path, &self.admin, none).await;
                assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
            }
        }
        sweep(&self.space.state).await.unwrap();
    }

    /// The name under which `who` is listed as removed.
    async fn listed(&self, who: UserId) -> Option<String> {
        let path = "/members/removed";
        let none = None::<Value>;
        let (status, all) = call_as(&self.space.app, "GET", path, &self.admin, none).await;
        assert_eq!(status, StatusCode::OK, "{all}");
        let who = who.to_string();
        let mine = all
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["user_id"] == *who);
        mine.map(|r| r["display_name"].as_str().unwrap().to_owned())
    }

    async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql)
            .fetch_one(&self.space.pool)
            .await
            .unwrap()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_ban_covers_whom_the_account_linked_until_it_is_lifted() {
    for service in BOTH {
        for how in [Gone::Swept, Gone::Deleted] {
            let mut w = World::new(service).await;
            w.make_guest(w.ada).await;
            w.links(&w.space.ada.clone()).await;
            w.removal("PUT", w.ada, None).await;
            w.goes(how).await;
            assert_eq!(w.author(w.message).await, Some(w.person), "{how:?}");
            w.bob_is_refused().await;
            w.links(&w.space.bob.clone()).await;
            w.is_unclaimed().await;
            assert_eq!(w.listed(w.ada).await.as_deref(), Some("Old Timer"));
            w.removal("DELETE", w.ada, None).await;
            w.becomes(w.message, w.bob).await;
            assert_eq!(w.listed(w.ada).await, None);
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_kick_goes_with_the_account_it_was_aimed_at() {
    for service in BOTH {
        for how in [Gone::Swept, Gone::Deleted] {
            let mut w = World::new(service).await;
            w.make_guest(w.ada).await;
            w.links(&w.space.ada.clone()).await;
            w.removal("PUT", w.ada, Some(json!({ "may_return": true })))
                .await;
            w.goes(how).await;
            w.links(&w.space.bob.clone()).await;
            w.becomes(w.message, w.bob).await;
        }
        let mut w = World::new(service).await;
        w.links(&w.space.ada.clone()).await;
        w.becomes(w.message, w.ada).await;
        w.removal("PUT", w.ada, Some(json!({ "may_return": true })))
            .await;
        w.goes(Gone::Deleted).await;
        let kept = "SELECT COUNT(*) FROM discord_members";
        assert_eq!(w.count(kept).await, 0, "{service:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_ban_covers_a_slack_link_that_no_copy_confirmed_until_it_is_lifted() {
    let mut w = World::new(Service::Slack).await;
    w.make_guest(w.ada).await;
    w.links(&w.space.ada.clone()).await;
    sqlx::query("UPDATE linked_accounts SET person = NULL")
        .execute(&w.space.pool)
        .await
        .unwrap();
    w.removal("PUT", w.ada, None).await;
    w.goes(Gone::Deleted).await;
    w.bob_is_refused().await;
    assert_eq!(w.listed(w.ada).await.as_deref(), Some("Old Timer"));
    w.removal("DELETE", w.ada, None).await;
    w.links(&w.space.bob.clone()).await;
    w.becomes(w.message, w.bob).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn two_bans_on_one_person_are_both_listed_and_lifted_one_by_one() {
    let w = World::new(Service::Discord).await;
    for (table, columns, who) in [
        ("discord_members", "snowflake, user_id", w.ada),
        ("discord_vouched", "snowflake, user_id, created_at", w.bob),
    ] {
        let values = if table == "discord_members" {
            "7, ?"
        } else {
            "7, ?, 1"
        };
        let sql = format!("INSERT INTO {table} ({columns}) VALUES ({values})");
        sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(who)
            .execute(&w.space.pool)
            .await
            .unwrap();
        w.removal("PUT", who, None).await;
        let path = format!("/members/{who}/account");
        let (status, why) = call_as(&w.space.app, "DELETE", &path, &w.admin, None::<Value>).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    }
    let barred = "SELECT COUNT(*) FROM barred_people WHERE snowflake = 7";
    assert!(w.listed(w.ada).await.is_some());
    assert!(
        w.listed(w.bob).await.is_some(),
        "the second ban is not listed"
    );
    w.removal("DELETE", w.ada, None).await;
    assert_eq!(w.listed(w.ada).await, None);
    assert!(w.listed(w.bob).await.is_some());
    assert!(w.count(barred).await > 0, "the second ban no longer holds");
    let stands = "SELECT COUNT(*) FROM discord_members m JOIN space_removals r
                  ON r.user_id = m.user_id WHERE m.snowflake = 7";
    assert_eq!(w.count(stands).await, 1, "the person stands for nobody");
    w.removal("DELETE", w.bob, None).await;
    assert_eq!(w.listed(w.bob).await, None);
    assert_eq!(w.count(barred).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_ban_on_a_deleted_account_is_listed_without_anything_it_erased() {
    let w = World::new(Service::Discord).await;
    sqlx::query("INSERT INTO discord_members (snowflake, user_id) VALUES (7, ?)")
        .bind(w.ada)
        .execute(&w.space.pool)
        .await
        .unwrap();
    w.removal("PUT", w.ada, None).await;
    w.goes(Gone::Deleted).await;
    assert_eq!(w.listed(w.ada).await.as_deref(), Some("Deleted user"));
    let stored = "SELECT COUNT(*) FROM users WHERE display_name = 'Deleted user'";
    assert_eq!(w.count(stored).await, 1);
    // An account deleted by an earlier version keeps the name it was given then.
    sqlx::query("UPDATE users SET display_name = 'Deleted User' WHERE id = ?")
        .bind(w.ada)
        .execute(&w.space.pool)
        .await
        .unwrap();
    assert_eq!(w.listed(w.ada).await.as_deref(), Some("Deleted user"));
}

#[tokio::test(flavor = "multi_thread")]
async fn asking_whether_a_person_is_barred_reads_no_table_of_links_in_full() {
    let w = World::new(Service::Discord).await;
    let steps: Vec<(i64, i64, i64, String)> =
        sqlx::query_as("EXPLAIN QUERY PLAN SELECT 1 FROM barred_people WHERE snowflake = 1")
            .fetch_all(&w.space.pool)
            .await
            .unwrap();
    let plan = steps.into_iter().map(|step| step.3).collect::<Vec<_>>();
    let plan = plan.join("\n");
    for index in ["by_discord_number", "by_person_number"] {
        assert!(plan.contains(index), "{plan}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_put_out_who_only_linked_is_known_too() {
    for service in BOTH {
        let mut w = World::new(service).await;
        w.make_guest(w.ada).await;
        w.links(&w.space.ada.clone()).await;
        w.removal("PUT", w.ada, None).await;
        w.bob_is_refused().await;
        let proven = "SELECT COUNT(*) FROM discord_people";
        assert_eq!(w.count(proven).await, 0, "{service:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_guest_who_deletes_their_own_account_is_erased_whom_they_linked() {
    for service in BOTH {
        let mut w = World::new(service).await;
        w.make_guest(w.ada).await;
        w.links(&w.space.ada.clone()).await;
        let body = Some(json!({}));
        let (status, why) = call_as(&w.space.app, "DELETE", "/account", &w.space.ada, body).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
        sweep(&w.space.state).await.unwrap();
        assert_eq!(w.author(w.message).await, None, "{service:?}");
        assert_eq!(w.count("SELECT COUNT(*) FROM imported_people").await, 0);
    }
}
