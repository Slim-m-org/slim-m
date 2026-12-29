// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a new account does before it is in, through the real routes (docs/join-checks.md).

mod approval;
mod asked_for;
mod bans_that_stay;
mod email;
mod email_limits;
mod held;
mod known_account;
mod limits;
mod notice_times;
mod quiet;
mod returning;
mod waiting_too_long;

use std::net::{IpAddr, SocketAddr};

use axum::Router;
use axum::extract::ConnectInfo;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use sqlx::SqlitePool;
use tower::ServiceExt as _;

use crate::support;
use support::app::{self, call, json_body_or_null};

/// An open Space with its owner.
struct Space {
    app: Router,
    store: Store,
    pool: SqlitePool,
    owner: String,
    owner_id: String,
    _guard: support::TestDbGuard,
}

/// Who registers, and from where.
#[derive(Default, Clone, Copy)]
struct From<'a> {
    address: Option<&'a str>,
    install: Option<&'a str>,
    invite: Option<&'a str>,
}

struct Person {
    id: String,
    token: String,
}

async fn space(prefix: &str) -> Space {
    let (store, pool, guard) = support::new_store_with_pool(prefix).await;
    let app = app::app(store.clone());
    let (owner, owner_id) = app::register_token_id(&store, "owner").await;
    let space = Space {
        app,
        store,
        pool,
        owner,
        owner_id,
        _guard: guard,
    };
    space.policy("open").await;
    space
}

impl Space {
    async fn ask(
        &self,
        token: &str,
        route: (&str, &str),
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        call(&self.app, route.0, route.1, Some(token), body).await
    }

    async fn policy(&self, policy: &str) {
        let body = json!({ "join_policy": policy });
        let (status, why) = self
            .ask(&self.owner, ("PATCH", "/space/settings"), Some(body))
            .await;
        assert_eq!(status, StatusCode::OK, "{why}");
    }

    async fn checks(&self, change: Value) -> Value {
        let (status, body) = self
            .ask(&self.owner, ("PATCH", "/space/join-checks"), Some(change))
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    /// Turns the rules gate on.
    async fn rules(&self) {
        let gate = json!({ "enabled": true, "rules": "be kind", "rules_channel_id": null,
            "joins_paused": false });
        let (status, why) = self
            .ask(&self.owner, ("PUT", "/space/join-gate"), Some(gate))
            .await;
        assert_eq!(status, StatusCode::OK, "{why}");
    }

    async fn post_from(
        &self,
        uri: &str,
        address: Option<&str>,
        body: Value,
    ) -> (StatusCode, Value) {
        let mut request = app::request("POST", uri, None, Some(body));
        if let Some(address) = address {
            let ip: IpAddr = address.parse().unwrap();
            request
                .extensions_mut()
                .insert(ConnectInfo(SocketAddr::new(ip, 4000)));
        }
        let response = self.app.clone().oneshot(request).await.unwrap();
        (response.status(), json_body_or_null(response).await)
    }

    async fn try_join(&self, name: &str, from: From<'_>) -> (StatusCode, Value) {
        let body = json!({ "username": name, "password": "hunter2hunter2", "device_name": "cli",
            "install_id": from.install, "invite_code": from.invite });
        self.post_from("/auth/register", from.address, body).await
    }

    async fn join(&self, name: &str, from: From<'_>) -> Person {
        let (status, body) = self.try_join(name, from).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        Person {
            id: body["user_id"].as_str().unwrap().to_owned(),
            token: body["access_token"].as_str().unwrap().to_owned(),
        }
    }

    async fn status(&self, person: &Person) -> Value {
        let (status, body) = self.ask(&person.token, ("GET", "/join/status"), None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    async fn steps(&self, person: &Person) -> Value {
        self.status(person).await["steps"].clone()
    }

    /// Whether the account can use the Space like a member.
    async fn is_in(&self, person: &Person) -> bool {
        let (status, _) = self.ask(&person.token, ("GET", "/members"), None).await;
        status == StatusCode::OK
    }

    async fn requests(&self) -> Vec<Value> {
        let (status, body) = self.ask(&self.owner, ("GET", "/join/requests"), None).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["requests"].as_array().unwrap().clone()
    }

    async fn reasons(&self, person: &Person) -> Value {
        let waiting = self.requests().await;
        let own = waiting.iter().find(|r| r["user_id"] == person.id);
        own.map_or(Value::Null, |r| r["reasons"].clone())
    }

    async fn answer(&self, token: &str, id: &str, answer: &str, body: Option<Value>) -> StatusCode {
        let route = format!("/join/requests/{id}/{answer}");
        self.ask(token, ("POST", &route), body).await.0
    }

    async fn accept(&self, person: &Person) -> StatusCode {
        self.answer(&self.owner, &person.id, "accept", None).await
    }

    async fn ban(&self, person: &Person) {
        let route = format!("/members/{}/removal", person.id);
        let (status, why) = self.ask(&self.owner, ("PUT", &route), None).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    }

    /// Gives `person` a role with `rights`.
    async fn trusts(&self, person: &Person, rights: Permissions) {
        // Role names are unique, so each person has a role of their own.
        let name = format!("helpers of {}", person.id);
        let role = json!({ "name": name, "permissions": rights.bits() });
        let (status, role) = self.ask(&self.owner, ("POST", "/roles"), Some(role)).await;
        assert!(status.is_success(), "{role}");
        let route = format!(
            "/members/{}/roles/{}",
            person.id,
            role["id"].as_str().unwrap()
        );
        let (status, why) = self.ask(&self.owner, ("PUT", &route), None).await;
        assert!(status.is_success(), "{why}");
    }

    async fn invite_by(&self, token: &str) -> String {
        let (status, body) = self.ask(token, ("POST", "/invites"), Some(json!({}))).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["code"].as_str().unwrap().to_owned()
    }

    async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql).fetch_one(&self.pool).await.unwrap()
    }
}
