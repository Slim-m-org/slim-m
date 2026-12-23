// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Polls with up to ten options and several votes: every pick counts, each
//! reader sees their own picks only, and an app that knows one vote loses none.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http;
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tower::ServiceExt;
use uuid::Uuid;

use crate::support;
use support::app::{json_body, request};
use support::ws::{connect, read_frame_of_type, serve};

struct World {
    store: Store,
    state: http::AppState,
    app: Router,
    channel: ChannelId,
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = support::new_store("slimm-polls-multiple").await;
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

struct Member {
    id: UserId,
    token: String,
    ticket: String,
}

impl World {
    async fn member(&self, name: &str) -> Member {
        let user = self.store.create_user(name, name).await.unwrap();
        let (token, ticket) = self.device(user.id).await;
        Member {
            id: user.id,
            token,
            ticket,
        }
    }

    async fn device(&self, user: UserId) -> (String, String) {
        let tokens = self.store.open_session(user, "device").await.unwrap();
        let ctx = self.store.authenticate(&tokens.access_token).await;
        let ticket = self.store.mint_ws_ticket(&ctx.unwrap().unwrap()).await;
        (tokens.access_token, ticket.unwrap().0)
    }

    async fn call(
        &self,
        method: &str,
        uri: &str,
        who: &Member,
        body: Option<Value>,
    ) -> (u16, Value) {
        let asked = request(method, uri, Some(&who.token), body);
        let answer = self.app.clone().oneshot(asked).await.unwrap();
        let status = answer.status();
        let body = match status {
            StatusCode::NO_CONTENT => Value::Null,
            _ => json_body(answer).await,
        };
        (status.as_u16(), body)
    }

    async fn ask(&self, who: &Member, count: usize, more: Value) -> (u16, Value) {
        let options: Vec<String> = (0..count).map(|n| format!("option {n}")).collect();
        let mut body = json!({
            "id": Uuid::now_v7().to_string(), "question": "which?", "options": options,
        });
        for (key, value) in more.as_object().unwrap() {
            body[key] = value.clone();
        }
        let uri = format!("/channels/{}/messages/polls", self.channel);
        self.call("POST", &uri, who, Some(body)).await
    }

    async fn vote(&self, who: &Member, poll: &str, ballot: Value) -> u16 {
        let uri = format!("/messages/{poll}/polls/vote");
        self.call("PUT", &uri, who, Some(ballot)).await.0
    }

    async fn read(&self, who: &Member) -> Value {
        let uri = format!("/channels/{}/messages", self.channel);
        self.call("GET", &uri, who, None).await.1[0]["poll"].clone()
    }
}

fn id(message: &Value) -> &str {
    message["id"].as_str().unwrap()
}

fn votes(poll: &Value) -> Vec<i64> {
    let options = poll["options"].as_array().unwrap();
    options
        .iter()
        .map(|o| o["votes"].as_i64().unwrap())
        .collect()
}

#[tokio::test]
async fn ten_options_fit_and_eleven_do_not() {
    let w = world().await;
    let ana = w.member("ana").await;
    let (status, sent) = w.ask(&ana, 10, json!({})).await;
    assert_eq!(status, 200, "{sent}");
    assert_eq!(sent["poll"]["multiple"], false);
    assert_eq!(w.vote(&ana, id(&sent), json!({"option": 9})).await, 204);
    assert_eq!(votes(&w.read(&ana).await)[9], 1);

    for count in [1, 11] {
        assert_eq!(w.ask(&ana, count, json!({})).await.0, 400, "{count}");
    }
    let both = json!({"multiple": true, "ranked": true});
    assert_eq!(w.ask(&ana, 3, both).await.0, 400);
    let long = "\u{4e00}".repeat(100);
    let wide = json!({"options": vec![long; 10], "content": "\u{4e00}".repeat(4000)});
    assert_eq!(
        w.ask(&ana, 10, wide).await.0,
        200,
        "every field at its limit"
    );
}

#[tokio::test]
async fn every_pick_counts_and_each_reader_sees_only_their_own() {
    let w = world().await;
    let (ana, ben, cy) = (
        w.member("ana").await,
        w.member("ben").await,
        w.member("cy").await,
    );
    let (_, sent) = w.ask(&ana, 4, json!({"multiple": true})).await;
    let poll = id(&sent);
    assert_eq!(sent["poll"]["multiple"], true);

    assert_eq!(w.vote(&ana, poll, json!({"options": [3, 0, 1]})).await, 204);
    assert_eq!(w.vote(&ben, poll, json!({"options": [1]})).await, 204);
    let for_ana = w.read(&ana).await;
    assert_eq!(votes(&for_ana), [1, 2, 0, 1]);
    assert_eq!(for_ana["total_votes"], 4);
    assert_eq!(for_ana["voted_options"], json!([0, 1, 3]));
    assert_eq!(for_ana["voted_option"], 0, "what an older app shows");
    assert_eq!(w.read(&ben).await["voted_options"], json!([1]));
    let for_cy = w.read(&cy).await;
    assert_eq!(
        (&for_cy["voted_options"], &for_cy["voted_option"]),
        (&Value::Null, &Value::Null)
    );

    assert_eq!(w.vote(&ana, poll, json!({"options": [2]})).await, 204);
    assert_eq!(votes(&w.read(&ana).await), [0, 1, 1, 0], "replaced as one");
    assert_eq!(w.vote(&ana, poll, json!({"options": []})).await, 204);
    let taken_back = w.read(&ana).await;
    assert_eq!(votes(&taken_back), [0, 1, 0, 0]);
    assert_eq!(taken_back["voted_options"], Value::Null);

    for wrong in [json!([0, 0]), json!([4]), json!([-1])] {
        assert_eq!(w.vote(&ana, poll, json!({"options": wrong})).await, 400);
    }
    let two = json!({"option": 1, "options": [1]});
    assert_eq!(w.vote(&ana, poll, two).await, 400);
    let (_, plain) = w.ask(&ana, 2, json!({})).await;
    assert_eq!(
        w.vote(&ana, id(&plain), json!({"options": [0, 1]})).await,
        400
    );
    assert_eq!(w.vote(&ana, id(&plain), json!({"options": []})).await, 400);
}

/// An app from before several votes sends one option to every poll.
#[tokio::test]
async fn an_older_app_votes_and_never_drops_picks_it_cannot_show() {
    let w = world().await;
    let ana = w.member("ana").await;
    let (_, sent) = w.ask(&ana, 6, json!({"multiple": true})).await;
    let poll = id(&sent);
    assert_eq!(w.vote(&ana, poll, json!({"option": 5})).await, 204);
    assert_eq!(w.vote(&ana, poll, json!({"option": 2})).await, 204);
    let read = w.read(&ana).await;
    assert_eq!(
        (&read["voted_option"], &read["total_votes"]),
        (&json!(2), &json!(1))
    );
    assert_eq!(
        read["voted_options"],
        json!([2]),
        "the newer app sees it too"
    );

    assert_eq!(w.vote(&ana, poll, json!({"options": [2, 4]})).await, 204);
    assert_eq!(w.vote(&ana, poll, json!({"option": 0})).await, 409);
    assert_eq!(w.read(&ana).await["voted_options"], json!([2, 4]));
}

#[tokio::test]
async fn the_voters_own_devices_hear_the_picks_and_nobody_else() {
    let w = world().await;
    let (ana, ben) = (w.member("ana").await, w.member("ben").await);
    let (_, sent) = w.ask(&ana, 3, json!({"multiple": true})).await;
    let phone = w.device(ana.id).await.1;
    let addr = serve(w.state.clone()).await;
    let mut phone = connect(addr, &phone).await;
    let mut bens = connect(addr, &ben.ticket).await;

    for (picks, first) in [(json!([2, 1]), json!(1)), (json!([]), Value::Null)] {
        assert_eq!(
            w.vote(&ana, id(&sent), json!({"options": picks})).await,
            204
        );
        let own = read_frame_of_type(&mut phone, "poll.voted").await;
        assert_eq!(
            own["voted_options"].as_array().unwrap().len(),
            picks.as_array().unwrap().len()
        );
        assert_eq!(own["voted_option"], first, "{own}");
        let other = read_frame_of_type(&mut bens, "poll.voted").await;
        assert!(
            other.get("voted_options").is_none() && other.get("voted_option").is_none(),
            "{other}"
        );
        assert_eq!(other["options"], own["options"]);
    }
}

#[tokio::test]
async fn deleting_an_account_takes_all_its_picks() {
    let w = world().await;
    let (ana, ben) = (w.member("ana").await, w.member("ben").await);
    // An account is only deleted where an administrator stays.
    let admins = w
        .store
        .create_role("admins", Permissions::ADMINISTRATOR, false);
    let admins = admins.await.unwrap();
    w.store.assign_role(ana.id, admins).await.unwrap();
    let (_, sent) = w.ask(&ana, 3, json!({"multiple": true})).await;
    assert_eq!(
        w.vote(&ben, id(&sent), json!({"options": [0, 2]})).await,
        204
    );
    assert_eq!(votes(&w.read(&ana).await), [1, 0, 1]);
    w.store.delete_account(ben.id).await.unwrap();
    assert_eq!(votes(&w.read(&ana).await), [0, 0, 0]);
}
