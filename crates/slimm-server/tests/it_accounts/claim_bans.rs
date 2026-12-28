// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a ban still covers once the banned account is gone, and what a member erases themselves.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::discord::import::sweep;

use super::claim_rules::{BOTH, World};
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

    async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql)
            .fetch_one(&self.space.pool)
            .await
            .unwrap()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn whom_a_banned_account_linked_stays_out_of_reach_without_it() {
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
        }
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
