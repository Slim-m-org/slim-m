// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Closing a poll early: its author or whoever manages messages may, everybody is told, no vote
//! lands afterwards, and a moderator doing it is written in the audit log.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http;
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tower::ServiceExt;
use uuid::Uuid;

use crate::private_threads::Desk;
use crate::support;
use support::app::{json_body, register_account, request};
use support::ws::{connect, read_frame_of_type, serve};

struct World {
    store: Store,
    state: http::AppState,
    app: Router,
    channel: ChannelId,
    _guard: support::TestDbGuard,
}

struct Member {
    token: String,
    ticket: String,
}

async fn world() -> World {
    let (store, guard) = support::new_store("slimm-poll-end").await;
    let everyone = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    store.create_role("everyone", everyone, true).await.unwrap();
    let channel = store.create_channel("general", "text").await.unwrap().id;
    let state = support::app::state(store.clone());
    World {
        app: http::router(state.clone()),
        store,
        state,
        channel,
        _guard: guard,
    }
}

impl World {
    async fn member(&self, name: &str, moderates: bool) -> Member {
        let user = self.store.create_user(name, name).await.unwrap();
        if moderates {
            let bits = Permissions::MANAGE_MESSAGES;
            let role = self.store.create_role(name, bits, false).await.unwrap();
            self.store.assign_role(user.id, role).await.unwrap();
        }
        let tokens = self.store.open_session(user.id, "device").await.unwrap();
        let ctx = self.store.authenticate(&tokens.access_token).await;
        let ticket = self.store.mint_ws_ticket(&ctx.unwrap().unwrap()).await;
        Member {
            token: tokens.access_token,
            ticket: ticket.unwrap().0,
        }
    }

    async fn call(&self, method: &str, uri: &str, who: &Member, body: Option<Value>) -> StatusCode {
        let asked = request(method, uri, Some(&who.token), body);
        self.app.clone().oneshot(asked).await.unwrap().status()
    }

    async fn ask(&self, who: &Member, extra: Value) -> String {
        let id = Uuid::now_v7().to_string();
        let mut body = json!({"id": id, "question": "which?", "options": ["a", "b"]});
        for (key, value) in extra.as_object().unwrap() {
            body[key] = value.clone();
        }
        let uri = format!("/channels/{}/messages/polls", self.channel);
        assert_eq!(
            self.call("POST", &uri, who, Some(body)).await,
            StatusCode::OK
        );
        id
    }

    async fn end(&self, who: &Member, poll: &str) -> StatusCode {
        let uri = format!("/messages/{poll}/polls/end");
        self.call("POST", &uri, who, None).await
    }

    async fn closed(&self, who: &Member) -> bool {
        let uri = format!("/channels/{}/messages", self.channel);
        let asked = request("GET", &uri, Some(&who.token), None);
        let answer = self.app.clone().oneshot(asked).await.unwrap();
        json_body(answer).await[0]["poll"]["closed"]
            .as_bool()
            .unwrap()
    }

    async fn audited(&self) -> Vec<String> {
        let page = self.store.admin_changes(None, 50).await.unwrap();
        let ends = page.into_iter().filter(|e| e.action == "poll.close");
        ends.map(|e| e.detail).collect()
    }
}

#[tokio::test]
async fn a_moderator_closes_anybody_s_poll_and_it_is_told_and_logged_once() {
    let w = world().await;
    let author = w.member("author", false).await;
    let moderator = w.member("moderator", true).await;
    let poll = w.ask(&author, json!({})).await;
    let addr = serve(w.state.clone()).await;
    let mut watching = connect(addr, &author.ticket).await;

    assert_eq!(w.end(&moderator, &poll).await, StatusCode::NO_CONTENT);
    let told = read_frame_of_type(&mut watching, "poll.voted").await;
    assert!(told["ended_at"].is_i64(), "{told}");
    assert!(w.closed(&author).await);

    assert_eq!(w.end(&moderator, &poll).await, StatusCode::NO_CONTENT);
    let logged = w.audited().await;
    assert_eq!(logged.len(), 1, "{logged:?}");
    assert!(logged[0].contains(&w.channel.to_string()), "{logged:?}");
}

#[tokio::test]
async fn another_member_cannot_and_the_author_leaves_no_row() {
    let w = world().await;
    let author = w.member("author", false).await;
    let other = w.member("other", false).await;
    let poll = w.ask(&author, json!({})).await;

    assert_eq!(w.end(&other, &poll).await, StatusCode::FORBIDDEN);
    assert!(!w.closed(&author).await);
    assert_eq!(w.end(&author, &poll).await, StatusCode::NO_CONTENT);
    assert!(w.closed(&author).await);
    assert!(w.audited().await.is_empty());
}

#[tokio::test]
async fn no_vote_of_any_kind_lands_on_a_closed_poll() {
    let w = world().await;
    let author = w.member("author", false).await;
    let moderator = w.member("moderator", true).await;
    for (kind, ballot) in [
        (json!({}), json!({"option": 0})),
        (json!({"ranked": true}), json!({"ranking": [1, 0]})),
        (json!({"multiple": true}), json!({"options": [0, 1]})),
    ] {
        let poll = w.ask(&author, kind).await;
        assert_eq!(w.end(&moderator, &poll).await, StatusCode::NO_CONTENT);
        let uri = format!("/messages/{poll}/polls/vote");
        let status = w.call("PUT", &uri, &author, Some(ballot)).await;
        assert_eq!(status, StatusCode::CONFLICT);
    }
}

#[tokio::test]
async fn the_log_of_a_close_in_a_private_thread_names_nothing_to_an_outsider() {
    let desk = Desk::open("poll-close-private").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    assert_eq!(desk.member(&admin.token, "PUT", member.id).await, 204);
    let auditor = register_account(&desk.app.store, "auditor").await;
    let bits = Permissions::MANAGE_SERVER;
    let role = desk.app.store.create_role("auditor", bits, false).await;
    let given = desk.app.store.assign_role(auditor.id, role.unwrap());
    given.await.unwrap();

    let poll = Uuid::now_v7().to_string();
    let body = json!({"id": poll, "question": "which?", "options": ["a", "b"]});
    let uri = format!("/channels/{}/messages/polls", desk.thread);
    let (status, said) = desk.ask(&member.token, "POST", &uri, Some(body)).await;
    assert_eq!(status, 200, "{said}");
    let uri = format!("/messages/{poll}/polls/end");
    assert_eq!(desk.ask(&admin.token, "POST", &uri, None).await.0, 204);

    let row = async |token: &str| {
        let (_, rows) = desk.ask(token, "GET", "/space/audit-log", None).await;
        let rows = rows.as_array().unwrap().clone();
        let close = rows.into_iter().find(|row| row["action"] == "poll.close");
        close.unwrap()["detail"].clone()
    };
    assert_eq!(row(&admin.token).await["channel_id"], desk.thread.as_str());
    assert_eq!(row(&auditor.token).await, json!({"redacted": true}));
}
