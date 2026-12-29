// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `POST /invites/{code}/role`: a member takes the role of an invite, under the checks a sign-up
//! with that code meets, and the preview names the role to them.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::RoleId;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;

use crate::support;
use support::app::{Account, app, call_as, register_account};

struct World {
    app: Router,
    store: Store,
    pool: sqlx::SqlitePool,
    owner: Account,
    nia: Account,
    team: RoleId,
    _guard: support::TestDbGuard,
}

async fn world(name: &str) -> World {
    let (store, pool, guard) = support::new_store_with_pool(name).await;
    let app = app(store.clone());
    let owner = register_account(&store, "owner").await;
    let nia = register_account(&store, "nia").await;
    let team = store
        .create_role("Team", Permissions::KICK_MEMBERS, false)
        .await
        .unwrap();
    World {
        app,
        store,
        pool,
        owner,
        nia,
        team,
        _guard: guard,
    }
}

impl World {
    async fn mint(&self, body: Value) -> String {
        let (status, made) =
            call_as(&self.app, "POST", "/invites", &self.owner.token, Some(body)).await;
        assert_eq!(status, StatusCode::OK, "{made}");
        made["code"].as_str().unwrap().to_owned()
    }

    async fn team_invite(&self) -> String {
        self.mint(json!({ "role_grant": self.team.to_string(), "max_uses": 2 }))
            .await
    }

    async fn take(&self, code: &str) -> StatusCode {
        let uri = format!("/invites/{code}/role");
        call_as(&self.app, "POST", &uri, &self.nia.token, None)
            .await
            .0
    }

    async fn preview(&self, code: &str, token: &str) -> Value {
        let uri = format!("/invites/{code}/check");
        call_as(&self.app, "GET", &uri, token, None).await.1
    }

    async fn holds_team(&self) -> bool {
        let holders = self.store.members_with_role(self.team).await.unwrap();
        holders.contains(&self.nia.id)
    }

    async fn uses(&self, code: &str) -> i64 {
        self.store.invite(code).await.unwrap().unwrap().uses
    }

    async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql).fetch_one(&self.pool).await.unwrap()
    }
}

#[tokio::test]
async fn a_member_takes_the_role_once_and_nobody_is_welcomed_again() {
    let w = world("slimm-invite-role").await;
    let code = w.team_invite().await;
    let named = w.preview(&code, &w.nia.token).await;
    assert_eq!(named["community"]["role_name"], "Team", "{named}");
    let stranger = w.preview(&code, "no-token").await;
    assert_eq!(stranger["community"].get("role_name"), None, "{stranger}");
    let messages = w.count("SELECT COUNT(*) FROM messages").await;

    assert_eq!(w.take(&code).await, StatusCode::NO_CONTENT);
    assert_eq!(w.take(&code).await, StatusCode::NO_CONTENT);

    assert!(w.holds_team().await);
    assert_eq!(w.uses(&code).await, 1);
    assert_eq!(w.count("SELECT COUNT(*) FROM messages").await, messages);
    let audited = w
        .count("SELECT COUNT(*) FROM admin_audit_log WHERE action = 'invite.role'")
        .await;
    assert!(audited >= 1);
    let (_, log) = call_as(&w.app, "GET", "/space/audit-log", &w.owner.token, None).await;
    let mut rows = log.as_array().unwrap().iter();
    let first = rows.rfind(|row| row["action"] == "invite.role").unwrap();
    assert_eq!(first["detail"]["params"]["role_id"], w.team.to_string());
    assert_eq!(first["role_names"][w.team.to_string()], "Team", "{log}");
    let held = w.preview(&code, &w.nia.token).await;
    assert_eq!(held["community"].get("role_name"), None, "{held}");
}

#[tokio::test]
async fn a_code_that_gives_no_role_is_not_spent() {
    let w = world("slimm-invite-role-none").await;
    let code = w.mint(json!({})).await;
    assert_eq!(w.take(&code).await, StatusCode::BAD_REQUEST);
    assert_eq!(w.uses(&code).await, 0);
}

#[tokio::test]
async fn a_withdrawn_or_waiting_or_timed_out_case_gives_nothing() {
    let w = world("slimm-invite-role-refused").await;
    let code = w.team_invite().await;
    w.store
        .set_member_timeout(w.nia.id, i64::MAX, None, w.owner.id)
        .await
        .unwrap();
    assert_eq!(w.take(&code).await, StatusCode::FORBIDDEN);
    w.store
        .clear_member_timeout(w.nia.id, w.owner.id)
        .await
        .unwrap();
    sqlx::query("INSERT INTO pending_members (user_id, since) VALUES (?, 0)")
        .bind(w.nia.id)
        .execute(&w.pool)
        .await
        .unwrap();
    assert_eq!(w.take(&code).await, StatusCode::FORBIDDEN);
    sqlx::query("DELETE FROM pending_members")
        .execute(&w.pool)
        .await
        .unwrap();
    let uri = format!("/invites/{code}");
    call_as(&w.app, "DELETE", &uri, &w.owner.token, None).await;

    assert_eq!(w.take(&code).await, StatusCode::BAD_REQUEST);

    assert!(!w.holds_team().await);
    assert_eq!(w.uses(&code).await, 0);
}
