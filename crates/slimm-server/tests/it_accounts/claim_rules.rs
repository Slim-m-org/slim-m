// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may take over a copied account by linking Discord or Slack.

use axum::Extension;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_server::http;
use slimm_server::http::portal_link::PortalLinks;
use slimm_server::http::trial_accounts::run_sweep_pass;
use slimm_server::ids::{MessageId, UserId};
use slimm_slack_reader::{person_number, workspace_number};
use uuid::Uuid;

use super::portal_link::{ANN, HERE, Space, arrive, space};
use super::trial_accounts::{DAY_MS, now_ms};
use crate::support;
use support::app::{call_as, json_body};
use support::discord_link::{complete_at, handoff_in};
use support::overwrite_harness::{KNOWN_PASSWORD, register_with_password};
use support::portal::{self, agree, agree_at_slack};

const BEN: (&str, &str) = ("T0HARBOUR", "U0BEN");

#[derive(Debug, Clone, Copy)]
pub(super) enum Service {
    Discord,
    Slack,
}

pub(super) const BOTH: [Service; 2] = [Service::Discord, Service::Slack];

impl Service {
    pub(super) fn name(self) -> &'static str {
        match self {
            Self::Discord => "discord",
            Self::Slack => "slack",
        }
    }

    fn number(self) -> i64 {
        match self {
            Self::Discord => ANN.0.parse().unwrap(),
            Self::Slack => person_number(BEN.1).0 as i64,
        }
    }
}

pub(super) struct World {
    pub(super) space: Space,
    pub(super) service: Service,
    pub(super) admin: String,
    pub(super) ada: UserId,
    pub(super) bob: UserId,
    pub(super) person: UserId,
    pub(super) message: MessageId,
}

impl World {
    pub(super) async fn new(service: Service) -> Self {
        // Nothing of this portal is used: `links` brings its own.
        let space = space(HERE, "http://127.0.0.1:9").await;
        let store = &space.state.store;
        let (admin, _) = register_with_password(store, "root").await;
        let id = async |name: &str| -> UserId {
            let sql = "SELECT id FROM users WHERE username = ?";
            let found = sqlx::query_scalar(sql).bind(name.to_owned());
            found.fetch_one(&space.pool).await.unwrap()
        };
        let (ada, bob) = (id("ada").await, id("bob").await);
        let person = UserId(Snowflake(service.number() as u64).imported_uuid(Kind::User, &[0; 32]));
        let mut world = Self {
            space,
            service,
            admin,
            ada,
            bob,
            person,
            message: MessageId(Uuid::now_v7()),
        };
        world.message = world.copy_in().await;
        world
    }

    /// What a copy leaves of the person: their account, and one more message of theirs.
    pub(super) async fn copy_in(&self) -> MessageId {
        let pool = &self.space.pool;
        let name = format!("old@{}", self.service.name());
        sqlx::query(
            "INSERT OR IGNORE INTO users (id, username, display_name, created_at, is_webhook)
             VALUES (?, ?, 'Old Timer', 1000, 1)",
        )
        .bind(self.person)
        .bind(&name)
        .execute(pool)
        .await
        .unwrap();
        let workspace = match self.service {
            Service::Discord => None,
            Service::Slack => Some(workspace_number(BEN.0).0 as i64),
        };
        sqlx::query(
            "INSERT INTO imported_people (user_id, snowflake, display_name, origin, workspace)
             VALUES (?, ?, 'Old Timer', ?, ?)",
        )
        .bind(self.person)
        .bind(self.service.number())
        .bind(self.service.name())
        .bind(workspace)
        .execute(pool)
        .await
        .unwrap();
        self.says(self.person).await
    }

    /// A message of `author`'s from long before anybody here had an account.
    async fn says(&self, author: UserId) -> MessageId {
        let store = &self.space.state.store;
        let name = Uuid::now_v7().to_string();
        let channel = store.create_channel(&name[24..], "text");
        let channel = channel.await.unwrap().id;
        let id = MessageId(Uuid::now_v7());
        sqlx::query(
            "INSERT INTO messages (id, channel_id, author_id, seq, content, created_at)
             VALUES (?, ?, ?, 1, 'from before', 2000)",
        )
        .bind(id)
        .bind(channel)
        .bind(author)
        .execute(&self.space.pool)
        .await
        .unwrap();
        id
    }

    pub(super) async fn links(&mut self, token: &str) -> Value {
        // The made-up services take each person's code once, so every visit has its own.
        let running = portal::run().await;
        let through = PortalLinks::at(&running.at, HERE).unwrap();
        through.look().await;
        self.space.app = http::router(self.space.state.clone()).layer(Extension(through));
        let app = &self.space.app;
        let path = format!("/me/links/{}/start", self.service.name());
        let (status, body) = call_as(app, "POST", &path, token, None::<Value>).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let url = body["url"].as_str().unwrap();
        let landed = match self.service {
            Service::Discord => agree(url, ANN).await,
            Service::Slack => agree_at_slack(url, BEN).await,
        };
        let (status, page) = arrive(&self.space, &landed).await;
        assert_eq!(status, StatusCode::OK, "{page}");
        let done = complete_at(self.service.name(), app, token, &handoff_in(&page)).await;
        assert_eq!(done.status(), StatusCode::OK);
        let (_, mine) = call_as(app, "GET", "/me/links", token, None::<Value>).await;
        assert_eq!(
            mine[0]["provider"],
            self.service.name(),
            "the link is saved"
        );
        json_body(done).await
    }

    pub(super) async fn author(&self, message: MessageId) -> Option<UserId> {
        sqlx::query_scalar("SELECT author_id FROM messages WHERE id = ?")
            .bind(message)
            .fetch_one(&self.space.pool)
            .await
            .unwrap()
    }

    /// Claimed messages move in the background.
    pub(super) async fn becomes(&self, message: MessageId, member: UserId) {
        for _ in 0..400 {
            if self.author(message).await == Some(member) {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(25)).await;
        }
        panic!("{:?}: the message never became theirs", self.service);
    }

    /// The copied account still waits, and `bob` has not become it.
    pub(super) async fn is_unclaimed(&self) {
        let (waiting, taken): (bool, bool) = sqlx::query_as(
            "SELECT EXISTS (SELECT 1 FROM imported_people WHERE user_id = ?1),
                    EXISTS (SELECT 1 FROM imported_people_claims WHERE imported_id = ?1 AND user_id = ?2)",
        )
        .bind(self.person)
        .bind(self.bob)
        .fetch_one(&self.space.pool)
        .await
        .unwrap();
        assert_eq!((waiting, taken), (true, false), "{:?}", self.service);
    }

    pub(super) async fn make_guest(&self, member: UserId) {
        sqlx::query(
            "INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, ?, ?)",
        )
        .bind(member)
        .bind(now_ms())
        .bind(now_ms())
        .execute(&self.space.pool)
        .await
        .unwrap();
    }

    pub(super) async fn sweep_after_a_week(&self) {
        run_sweep_pass(&self.space.state, now_ms() + 8 * DAY_MS).await;
    }

    pub(super) async fn removal(&self, method: &str, who: UserId, body: Option<Value>) {
        let path = format!("/members/{who}/removal");
        let (status, why) = call_as(&self.space.app, method, &path, &self.admin, body).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_guest_claims_nothing_and_no_history_goes_with_them() {
    for service in BOTH {
        let mut w = World::new(service).await;
        w.make_guest(w.ada).await;
        w.links(&w.space.ada.clone()).await;
        w.is_unclaimed().await;
        w.sweep_after_a_week().await;
        slimm_server::discord::import::sweep(&w.space.state)
            .await
            .unwrap();
        assert_eq!(w.author(w.message).await, Some(w.person), "{service:?}");
        w.links(&w.space.bob.clone()).await;
        w.becomes(w.message, w.bob).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn keeping_the_account_claims_by_itself() {
    for service in BOTH {
        let mut w = World::new(service).await;
        w.make_guest(w.ada).await;
        w.links(&w.space.ada.clone()).await;
        w.is_unclaimed().await;
        let body = json!({ "password": KNOWN_PASSWORD });
        let (status, why) = call_as(
            &w.space.app,
            "POST",
            "/account/keep",
            &w.space.ada,
            Some(body),
        )
        .await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
        w.becomes(w.message, w.ada).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_guest_who_holds_copied_history_is_not_swept() {
    for service in BOTH {
        // Claimed while a guest, as servers before this rule allowed.
        let mut w = World::new(service).await;
        w.links(&w.space.ada.clone()).await;
        w.becomes(w.message, w.ada).await;
        w.make_guest(w.ada).await;
        w.sweep_after_a_week().await;
        assert_eq!(w.author(w.message).await, Some(w.ada), "{service:?}");

        // A copy wrote as them, and nothing else records it.
        let w = World::new(service).await;
        w.make_guest(w.ada).await;
        let copied = w.says(w.ada).await;
        w.sweep_after_a_week().await;
        assert_eq!(w.author(copied).await, Some(w.ada), "{service:?}");
        let next = w.space.state.store.ageing_out().await.unwrap();
        assert!(!next.iter().any(|due| due.sweep == "trial_accounts"));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn whom_the_space_put_out_is_claimed_once_they_are_let_back() {
    for service in BOTH {
        for kick in [false, true] {
            let mut w = World::new(service).await;
            w.removal("PUT", w.person, Some(json!({ "may_return": kick })))
                .await;
            w.links(&w.space.ada.clone()).await;
            w.is_unclaimed().await;
            assert_eq!(w.author(w.message).await, Some(w.person), "{service:?}");
            w.removal("DELETE", w.person, None).await;
            w.becomes(w.message, w.ada).await;
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_second_account_gets_nothing_of_a_member_who_was_put_out() {
    for service in BOTH {
        let mut w = World::new(service).await;
        w.links(&w.space.ada.clone()).await;
        w.becomes(w.message, w.ada).await;
        let store = &w.space.state.store;
        store.unlink_account(w.ada, service.name()).await.unwrap();
        w.removal("PUT", w.ada, None).await;
        let later = w.copy_in().await;

        w.links(&w.space.bob.clone()).await;
        w.is_unclaimed().await;
        assert_eq!(w.author(later).await, Some(w.person), "{service:?}");

        let path = format!("/discord-import/people/{}/claim-code", w.person);
        let body = json!({ "password": KNOWN_PASSWORD });
        let (status, why) = call_as(&w.space.app, "POST", &path, &w.admin, Some(body)).await;
        assert_eq!(status, StatusCode::CONFLICT, "{why}");
        let ask = json!({ "person_id": w.person.to_string() });
        let (status, why) = call_as(
            &w.space.app,
            "POST",
            "/me/claim-request",
            &w.space.bob,
            Some(ask),
        )
        .await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{why}");

        w.removal("DELETE", w.ada, None).await;
        w.becomes(later, w.bob).await;
    }
}
