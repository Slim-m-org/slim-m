// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever asks for an account that waits, or counts and lists accounts, is answered as if it did
//! not exist, unless they let people in.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::media::Media;
use slimm_server::permissions::Permissions;

use super::{From, Person, Space, space};
use crate::support::app;
use crate::support::images::small_png;
use crate::support::overwrite_harness::general_channel_id;

/// Rights that reach far, without the one to let people in.
const CARETAKER: Permissions = Permissions::MANAGE_SERVER.union(Permissions::MANAGE_ROLES);

struct Asked {
    space: Space,
    robin: Person,
    caretaker: Person,
    doorkeeper: Person,
    media: Media,
}

async fn asked(prefix: &str) -> Asked {
    let mut space = space(prefix).await;
    let media = Media::for_tests();
    space.app = app::builder(space.store.clone())
        .media(media.clone())
        .router();
    space.checks(json!({"approval": true})).await;
    // A new account's picture is shown to nobody, which would answer for the wrong reason.
    let no_limit = Some(json!({"new_account_limit_seconds": 0}));
    let route = ("PATCH", "/space/settings");
    let (status, why) = space.ask(&space.owner, route, no_limit).await;
    assert_eq!(status, StatusCode::OK, "{why}");
    let caretaker = space.join("caretaker", From::default()).await;
    let doorkeeper = space.join("door", From::default()).await;
    for person in [&caretaker, &doorkeeper] {
        assert_eq!(space.accept(person).await, StatusCode::NO_CONTENT);
    }
    space.trusts(&caretaker, CARETAKER).await;
    let door = CARETAKER.union(Permissions::KICK_MEMBERS);
    space.trusts(&doorkeeper, door).await;
    let robin = space.join("robin", From::default()).await;
    Asked {
        space,
        robin,
        caretaker,
        doorkeeper,
        media,
    }
}

type Route = (&'static str, String, Option<Value>);

/// Every route that takes the id of any account, for `id`.
fn by_id(id: &str, canvas: &str) -> Vec<Route> {
    let report = json!({"subject_kind": "user", "subject_id": id, "reason": "spam"});
    let place = json!({"x": 0.0, "y": 0.0, "w": 100.0, "h": 100.0,
        "locked": false, "sent_to_back": false});
    let note = json!({"body": "met at the fair"});
    let allowed = format!("/notifications/schedule/allowed-users/{id}");
    let slot = format!("/channels/{canvas}/canvas/media-slots/camera/{id}");
    vec![
        ("GET", format!("/users/{id}"), None),
        ("GET", format!("/users/{id}/links"), None),
        ("GET", format!("/users/{id}/links/discord/avatar"), None),
        ("GET", format!("/users/{id}/note"), None),
        ("PUT", format!("/users/{id}/note"), Some(note)),
        ("POST", "/reports".to_owned(), Some(report)),
        ("GET", format!("/members/{id}/hidden-channels"), None),
        ("PUT", allowed, None),
        ("PUT", slot, Some(place)),
    ]
}

impl Asked {
    async fn answers(&self, token: &str, routes: Vec<Route>) -> Vec<(String, StatusCode, Value)> {
        let mut answers = Vec::new();
        for (method, route, body) in routes {
            let (status, said) = self.space.ask(token, (method, &route), body).await;
            // Which of them it is, without the id it was asked for.
            let kind = route.split('/').nth(1).unwrap();
            answers.push((format!("{method} {kind}"), status, said));
        }
        answers
    }

    /// A channel with a board.
    async fn board(&self) -> String {
        let board = self.space.store.create_channel("board", "canvas").await;
        board.unwrap().id.to_string()
    }

    /// A linked account with a picture and a channel that is closed to robin, for the routes to
    /// find something.
    async fn has_a_past(&self) {
        let user = UserId(self.robin.id.parse().unwrap());
        sqlx::query(
            "INSERT INTO linked_accounts (user_id, provider, external_id, username, linked_at,
                 avatar_updated_at) VALUES (?, 'discord', '81', 'robin.old', 1, 1)",
        )
        .bind(user)
        .execute(&self.space.pool)
        .await
        .unwrap();
        let picture = self
            .media
            .write_linked_avatar("discord", &self.robin.id, small_png());
        picture.await.unwrap();
        let general = general_channel_id(&self.space.store).await;
        let route = format!("/channels/{general}/overwrites/member/{}", self.robin.id);
        let shut = json!({"allow": 0, "deny": Permissions::VIEW_CHANNEL.bits()});
        let owner = &self.space.owner;
        let (status, why) = self.space.ask(owner, ("PUT", &route), Some(shut)).await;
        assert!(status.is_success(), "{why}");
    }
}

#[tokio::test]
async fn somebody_who_waits_is_answered_for_like_an_id_nobody_has() {
    let asked = asked("asked-by-id").await;
    asked.has_a_past().await;
    let canvas = asked.board().await;
    let nobody = uuid::Uuid::now_v7().to_string();
    let token = &asked.caretaker.token;
    let waiting = asked.answers(token, by_id(&asked.robin.id, &canvas)).await;
    let unknown = asked.answers(token, by_id(&nobody, &canvas)).await;
    let differ: Vec<_> = waiting
        .iter()
        .zip(&unknown)
        .filter(|(a, b)| a != b)
        .collect();
    assert!(differ.is_empty(), "{differ:#?}");
}

#[tokio::test]
async fn whoever_lets_people_in_still_finds_them() {
    let asked = asked("asked-by-door").await;
    asked.has_a_past().await;
    let canvas = asked.board().await;
    let token = &asked.doorkeeper.token;
    let answers = asked.answers(token, by_id(&asked.robin.id, &canvas)).await;
    for (what, status, said) in &answers {
        assert!(status.is_success(), "{what}: {said}");
    }
    assert_eq!(answers[1].2[0]["username"], "robin.old");
    assert_eq!(answers[6].2["channel_ids"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_bot_is_told_no_rights_of_somebody_who_waits() {
    let asked = asked("asked-rights").await;
    let bot = Some(json!({"username": "greeter"}));
    let owner = &asked.space.owner;
    let (_, bot) = asked.space.ask(owner, ("POST", "/bots"), bot).await;
    let token = bot["token"].as_str().unwrap();
    let nobody = uuid::Uuid::now_v7().to_string();
    let mut answers = Vec::new();
    for id in [&asked.robin.id, &nobody] {
        let route = format!("/members/{id}/permissions");
        answers.push(asked.space.ask(token, ("GET", &route), None).await);
    }
    assert_eq!(answers[0], answers[1]);
    assert_eq!(answers[0].0, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn nobody_who_waits_is_listed_with_when_they_were_here() {
    let asked = asked("asked-last-online").await;
    let route = ("GET", "/members/last-online");
    let listed = async || {
        let token = &asked.caretaker.token;
        let (status, all) = asked.space.ask(token, route, None).await;
        assert_eq!(status, StatusCode::OK, "{all}");
        all.to_string()
    };
    assert!(!listed().await.contains(&asked.robin.id));
    assert!(listed().await.contains(&asked.doorkeeper.id));
    asked.space.accept(&asked.robin).await;
    assert!(listed().await.contains(&asked.robin.id));
}

#[tokio::test]
async fn a_role_counts_its_people_without_those_who_wait() {
    let asked = asked("asked-counts").await;
    let owner = &asked.space.owner;
    let fans = Some(json!({"name": "Fans", "permissions": 0}));
    let (_, role) = asked.space.ask(owner, ("POST", "/roles"), fans).await;
    let role = role["id"].as_str().unwrap();
    for person in [&asked.robin, &asked.caretaker] {
        let give = format!("/members/{}/roles/{role}", person.id);
        let (status, why) = asked.space.ask(owner, ("PUT", &give), None).await;
        assert!(status.is_success(), "{why}");
    }
    let counted = async || {
        let (_, all) = asked.space.ask(owner, ("GET", "/roles"), None).await;
        let mut all = all.as_array().unwrap().iter();
        let listed = all.find(|one| one["id"] == role).unwrap()["member_count"].clone();
        let route = format!("/roles/{role}");
        let rename = Some(json!({"name": "Fans"}));
        let (_, one) = asked.space.ask(owner, ("PATCH", &route), rename).await;
        (listed, one["member_count"].clone())
    };
    assert_eq!(counted().await, (json!(1), json!(1)));
    asked.space.accept(&asked.robin).await;
    assert_eq!(counted().await, (json!(2), json!(2)));
}
