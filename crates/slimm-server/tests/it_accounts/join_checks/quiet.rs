// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is done to or by an account that waits is news for those who let people in and for nobody
//! else, whichever connection they listen on.

use axum::Extension;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::http::portal_link::PortalLinks;
use slimm_server::hub::{Event, Hub};
use slimm_server::permissions::Permissions;
use tokio::sync::broadcast::Receiver;

use super::known_account::{copied, link};
use super::{From, Person, Space, space};
use crate::portal_link::HERE;
use crate::support::app;
use crate::support::ws::{Client, connect, read_frame, serve_router};

type Route<'a> = (&'a str, &'a str);

/// A Space where robin waits, with everybody listening whom an event could reach.
struct Room {
    space: Space,
    robin: Person,
    ann: Person,
    hub: Hub,
    /// Every consumer reads from here, the modules and the Discord-compatible gateway included.
    events: Receiver<Event>,
    member: Client,
    bot: Client,
    doorkeeper: Client,
}

async fn room(prefix: &str) -> Room {
    room_in(space(prefix).await, |router| router).await
}

async fn room_in(mut space: Space, with: impl Fn(axum::Router) -> axum::Router) -> Room {
    let hub = Hub::new();
    space.app = with(app::builder(space.store.clone()).hub(hub.clone()).router());
    space.checks(json!({"approval": true})).await;
    let ann = space.join("ann", From::default()).await;
    let door = space.join("door", From::default()).await;
    for person in [&ann, &door] {
        assert_eq!(space.accept(person).await, StatusCode::NO_CONTENT);
        // Where there are rules, nobody has rights before they accepted them.
        let rules = ("POST", "/space/rules/accept");
        let (status, _) = space.ask(&person.token, rules, None).await;
        assert_eq!(status, StatusCode::NO_CONTENT);
    }
    space.trusts(&door, Permissions::KICK_MEMBERS).await;
    let bot = Some(json!({"username": "greeter"}));
    let (_, bot) = space.ask(&space.owner, ("POST", "/bots"), bot).await;
    let robin = space.join("robin", From::default()).await;
    let address = serve_router(space.app.clone()).await;
    let mut open = Vec::new();
    for token in [&ann.token, bot["token"].as_str().unwrap(), &door.token] {
        let (_, ticket) = space.ask(token, ("POST", "/auth/ws-ticket"), None).await;
        open.push(connect(address, ticket["ticket"].as_str().unwrap()).await);
    }
    let [member, bot, doorkeeper] = open.try_into().ok().unwrap();
    let mut room = Room {
        events: hub.subscribe(),
        space,
        robin,
        ann,
        hub,
        member,
        bot,
        doorkeeper,
    };
    room.heard().await;
    room
}

/// What each listener was sent, one frame a line.
struct Heard {
    raw: Vec<String>,
    member: Vec<String>,
    bot: Vec<String>,
    doorkeeper: Vec<String>,
}

/// Everything that came before a frame which is sent last and to everybody.
async fn frames_until_marker(client: &mut Client) -> Vec<String> {
    let mut frames = Vec::new();
    loop {
        let frame = read_frame(client).await;
        if frame["type"] == "category.changed" {
            return frames;
        }
        frames.push(frame.to_string());
    }
}

fn names(lines: &[String], word: &str) -> bool {
    lines.iter().any(|line| line.contains(word))
}

impl Room {
    async fn heard(&mut self) -> Heard {
        let mut raw = Vec::new();
        while let Ok(event) = self.events.try_recv() {
            raw.push(format!("{event:?}"));
        }
        self.hub.publish(Event::CategoryChanged);
        let heard = Heard {
            raw,
            member: frames_until_marker(&mut self.member).await,
            bot: frames_until_marker(&mut self.bot).await,
            doorkeeper: frames_until_marker(&mut self.doorkeeper).await,
        };
        let _ = self.events.try_recv();
        heard
    }

    async fn act(&mut self, token: &str, route: Route<'_>, body: Option<Value>) -> Heard {
        let (status, why) = self.space.ask(token, route, body).await;
        assert!(status.is_success(), "{route:?}: {status} {why}");
        self.heard().await
    }

    /// Does all of it and lists what robin, who waits, was named in or the doorkeeper missed.
    async fn quietly(&mut self, token: &str, acts: &[(Route<'_>, Option<Value>)]) {
        let robin = self.robin.id.clone();
        let mut wrong = Vec::new();
        for (route, body) in acts {
            let heard = self.act(token, *route, body.clone()).await;
            // Those two close robin's own connections and reach nobody else.
            let is_public = |line: &&String| !line.contains("Session");
            let raw: Vec<String> = heard.raw.iter().filter(is_public).cloned().collect();
            for (who, lines) in [
                ("hub", &raw),
                ("member", &heard.member),
                ("bot", &heard.bot),
            ] {
                if names(lines, &robin) {
                    wrong.push(format!("{route:?}: {who} heard {lines:?}"));
                }
            }
            for (who, lines) in [("member", &heard.member), ("bot", &heard.bot)] {
                if names(lines, "join_requests.changed") {
                    wrong.push(format!("{route:?}: {who} heard that somebody waits"));
                }
            }
            if !names(&heard.doorkeeper, "join_requests.changed") {
                wrong.push(format!("{route:?}: the doorkeeper was not told"));
            }
        }
        assert!(wrong.is_empty(), "{wrong:#?}");
    }

    async fn role(&self) -> String {
        let fans = json!({"name": "Fans", "permissions": 0});
        let route = ("POST", "/roles");
        let (_, role) = self.space.ask(&self.space.owner, route, Some(fans)).await;
        role["id"].as_str().unwrap().to_owned()
    }
}

#[tokio::test]
async fn a_ban_a_kick_and_letting_back_are_quiet() {
    let mut room = room("quiet-ban").await;
    let removal = format!("/members/{}/removal", room.robin.id);
    let owner = room.space.owner.clone();
    let acts = [
        (("PUT", removal.as_str()), Some(json!({}))),
        (("DELETE", removal.as_str()), None),
        (("PUT", removal.as_str()), Some(json!({"may_return": true}))),
        (("DELETE", removal.as_str()), None),
    ];
    room.quietly(&owner, &acts).await;
}

#[tokio::test]
async fn of_several_put_out_together_only_the_member_is_seen_leaving() {
    let mut room = room("quiet-ban-several").await;
    let (robin, ann) = (room.robin.id.clone(), room.ann.id.clone());
    let sam = room.space.join("sam", From::default()).await;
    assert_eq!(room.space.accept(&sam).await, StatusCode::NO_CONTENT);
    room.heard().await;
    let owner = room.space.owner.clone();
    let both = Some(json!({"user_ids": [robin, sam.id]}));
    let route = ("POST", "/members/bulk-removal");
    let heard = room.act(&owner, route, both).await;
    for lines in [&heard.member, &heard.bot, &heard.doorkeeper] {
        assert!(!names(lines, &robin), "{lines:?}");
        assert!(names(lines, "member.removed"), "{lines:?}");
        assert!(names(lines, &sam.id), "{lines:?}");
    }
    assert!(names(&heard.doorkeeper, "join_requests.changed"));
    assert!(!names(&heard.member, "join_requests.changed"));
    assert!(!names(&heard.member, &ann), "ann is still in");
}

#[tokio::test]
async fn a_timeout_and_its_end_are_quiet() {
    let mut room = room("quiet-timeout").await;
    let one = format!("/members/{}/timeout", room.robin.id);
    let minute = json!({"duration_seconds": 60});
    let several = json!({"duration_seconds": 90, "user_ids": [room.robin.id]});
    let owner = room.space.owner.clone();
    let acts = [
        (("PUT", one.as_str()), Some(minute)),
        (("DELETE", one.as_str()), None),
        (("POST", "/members/bulk-timeout"), Some(several)),
    ];
    room.quietly(&owner, &acts).await;
}

#[tokio::test]
async fn being_silenced_in_calls_is_quiet() {
    let mut room = room("quiet-silence").await;
    let route = format!("/members/{}/voice-silence", room.robin.id);
    let owner = room.space.owner.clone();
    let muted = json!({"muted": true, "deafened": false});
    let free = json!({"muted": false, "deafened": false});
    let acts = [
        (("PUT", route.as_str()), Some(muted)),
        (("PUT", route.as_str()), Some(free)),
    ];
    room.quietly(&owner, &acts).await;
}

#[tokio::test]
async fn a_role_given_or_taken_is_quiet() {
    let mut room = room("quiet-role").await;
    let route = format!("/members/{}/roles/{}", room.robin.id, room.role().await);
    room.heard().await;
    let owner = room.space.owner.clone();
    let acts = [
        (("PUT", route.as_str()), None),
        (("DELETE", route.as_str()), None),
    ];
    room.quietly(&owner, &acts).await;
}

#[tokio::test]
async fn a_nickname_and_lifted_limits_are_quiet() {
    let mut room = room("quiet-nickname").await;
    let nickname = format!("/members/{}/nickname", room.robin.id);
    let limits = format!("/members/{}/new-account", room.robin.id);
    let owner = room.space.owner.clone();
    let acts = [
        (("PUT", nickname.as_str()), Some(json!({"nickname": "Rob"}))),
        (("DELETE", nickname.as_str()), None),
        (("DELETE", limits.as_str()), None),
    ];
    room.quietly(&owner, &acts).await;
}

#[tokio::test]
async fn what_the_person_does_while_waiting_is_quiet() {
    let mut space = space("quiet-own").await;
    space.rules().await;
    space.app = app::app(space.store.clone());
    let mut room = room_in(space, |router| router).await;
    let token = room.robin.token.clone();
    let password = json!({"password": "hunter2hunter2"});
    let acts = [
        (("PATCH", "/me"), Some(json!({"display_name": "Rob"}))),
        (("POST", "/space/rules/accept"), None),
        (("DELETE", "/account"), Some(password)),
    ];
    room.quietly(&token, &acts).await;
}

#[tokio::test]
async fn a_linked_account_is_quiet_until_its_person_is_in() {
    let (space, running) = copied("quiet-link", &[crate::portal_link::ANN.0]).await;
    let links = PortalLinks::at(&running.at, HERE).unwrap();
    links.look().await;
    let mut room = room_in(space, |router| router.layer(Extension(links.clone()))).await;
    let status = link(&room.space, &room.robin.token, "discord").await;
    assert_eq!(status, StatusCode::OK);
    let heard = room.heard().await;
    let robin = &room.robin.id;
    assert!(!names(&heard.raw, robin), "{:?}", heard.raw);
    assert!(names(&heard.doorkeeper, "join_requests.changed"));
}

#[tokio::test]
async fn an_account_deleted_or_turned_down_is_quiet() {
    let mut room = room("quiet-deleted").await;
    let owner = room.space.owner.clone();
    let account = format!("/members/{}/account", room.robin.id);
    room.quietly(&owner, &[(("DELETE", account.as_str()), None)])
        .await;
    room.robin = room.space.join("robin2", From::default()).await;
    room.heard().await;
    let decline = format!("/join/requests/{}/decline", room.robin.id);
    let act = (("POST", decline.as_str()), Some(json!({"ban": true})));
    room.quietly(&owner, &[act]).await;
}

/// What was quiet before is news again once the person is in.
#[tokio::test]
async fn members_hear_of_somebody_who_was_let_in() {
    let mut room = room("quiet-let-in").await;
    let owner = room.space.owner.clone();
    let robin = room.robin.id.clone();
    let accept = format!("/join/requests/{robin}/accept");
    let heard = room.act(&owner, ("POST", &accept), None).await;
    for lines in [&heard.member, &heard.bot] {
        assert!(names(lines, "member.joined"), "{lines:?}");
    }
    let timeout = format!("/members/{robin}/timeout");
    let silence = format!("/members/{robin}/voice-silence");
    let role = format!("/members/{robin}/roles/{}", room.role().await);
    let removal = format!("/members/{robin}/removal");
    let muted = json!({"muted": true, "deafened": false});
    for (route, body, kind) in [
        (
            ("PUT", &timeout),
            Some(json!({"duration_seconds": 60})),
            "member.timeout",
        ),
        (("PUT", &silence), Some(muted), "voice.silence"),
        (("PUT", &role), None, "member.role_changed"),
        (("DELETE", &role), None, "member.role_changed"),
        (("PUT", &removal), Some(json!({})), "member.removed"),
        (("DELETE", &removal), None, "member.restored"),
    ] {
        let heard = room.act(&owner, (route.0, route.1), body).await;
        for lines in [&heard.member, &heard.bot] {
            let is_told = lines
                .iter()
                .any(|line| line.contains(kind) && line.contains(&robin));
            assert!(is_told, "{route:?}: {lines:?}");
        }
    }
}

/// Without knowing who waits nobody can be named, and a right that was taken still has to end a
/// running call, which goes by this event.
#[tokio::test]
async fn a_right_taken_while_the_list_cannot_be_read_still_counts_at_once() {
    let mut room = room("quiet-unread").await;
    let (owner, ann) = (room.space.owner.clone(), room.ann.id.clone());
    // Reading who waits fails from the moment somebody has a timeout.
    sqlx::raw_sql(
        "ALTER TABLE pending_members RENAME TO pending_members_away;
         CREATE VIEW pending_members AS
             SELECT * FROM pending_members_away UNION ALL
             SELECT user_id, 0, 0, 0, 0, 0, 0, 0, abs(-9223372036854775807 - (until > 0))
             FROM member_timeouts;",
    )
    .execute(&room.space.pool)
    .await
    .unwrap();
    let timeout = format!("/members/{ann}/timeout");
    let minute = Some(json!({"duration_seconds": 60}));
    let heard = room.act(&owner, ("PUT", &timeout), minute).await;
    assert!(names(&heard.raw, "JoinRequestsChanged"), "{:?}", heard.raw);
    assert!(
        names(&heard.raw, "JoinGateChanged { user_id: None }"),
        "{:?}",
        heard.raw
    );
    assert!(!names(&heard.raw, &ann), "{:?}", heard.raw);
}
