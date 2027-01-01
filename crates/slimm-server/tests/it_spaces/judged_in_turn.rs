// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A right that goes while a change waits for its turn to write: the change is judged in that
//! turn, so it is refused.
//!
//! Each case holds the write, sends the request, takes the role away in it and only then lets go.

use std::time::Duration;

use axum::body::{Body, to_bytes};
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::http::bring_in;
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use tower::ServiceExt as _;
use uuid::Uuid;

use crate::support::app::{Account, TestApp, state};
use crate::support::images::png;

struct Desk {
    app: TestApp,
    /// Has every right through one role. A bot, because a password check would itself write.
    keeper: Account,
    /// Somebody copied from Discord whom nobody claimed.
    copied: UserId,
}

type Ask<'a> = (&'a str, &'a str, &'a str, Option<Value>);

impl Desk {
    async fn open(name: &str) -> Self {
        let app = TestApp::start(name).await;
        let store = &app.store;
        let role = store.create_role("keeper", Permissions::ADMINISTRATOR, false);
        let role = role.await.unwrap();
        let bot = store.create_bot("keeper", "Keeper", Permissions::NONE, app.admin.id);
        let bot = bot.await.unwrap();
        let keeper = Account {
            id: bot.bot.user_id,
            token: bot.token,
        };
        store.assign_role(keeper.id, role).await.unwrap();
        let copied = store.create_user("robin", "Robin").await.unwrap().id;
        for sql in [
            "UPDATE users SET is_webhook = 1 WHERE id = ?",
            "INSERT INTO imported_people (user_id, snowflake, display_name) VALUES (?, 4242, 'Robin')",
        ] {
            let done = sqlx::query(sql).bind(copied).execute(&app.pool).await;
            done.unwrap();
        }
        // Made on first use, which is itself a write.
        store.discord_key().await.unwrap();
        Self {
            app,
            keeper,
            copied,
        }
    }

    async fn ok(&self, (token, method, path, body): Ask<'_>) -> Value {
        let (status, said) = self.app.call(method, path, token, body).await;
        assert!(status.is_success(), "{method} {path} {status} {said}");
        said
    }

    /// Sends `asked` as `token` while the write is held, and ends with the keeper's role gone.
    async fn while_demoted(&self, token: &str, mut asked: Request<Body>) -> StatusCode {
        // A token's first use is itself a write, which would wait before anything is judged.
        self.ok((token, "GET", "/channels", None)).await;
        let bearer = format!("Bearer {token}").parse().unwrap();
        asked.headers_mut().insert("authorization", bearer);
        let request = self.app.router.clone().oneshot(asked);
        self.demoted_during(request).await.unwrap().status()
    }

    /// Runs `work` while the write is held, and ends with the keeper's role gone.
    async fn demoted_during<T: Send + 'static>(
        &self,
        work: impl Future<Output = T> + Send + 'static,
    ) -> T {
        let mut held = self.app.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
        let work = tokio::spawn(work);
        tokio::time::sleep(Duration::from_millis(400)).await;
        assert!(!work.is_finished(), "nothing waits for the turn");
        sqlx::query("DELETE FROM member_roles WHERE user_id = ?")
            .bind(self.keeper.id)
            .execute(&mut *held)
            .await
            .unwrap();
        held.commit().await.unwrap();
        work.await.unwrap()
    }

    async fn count(&self, sql: &'static str) -> i64 {
        let counted = sqlx::query_scalar(sql).fetch_one(&self.app.pool);
        counted.await.unwrap()
    }
}

fn asking(method: &str, path: &str, body: Option<Value>) -> Request<Body> {
    let asked = Request::builder().method(method).uri(path);
    let asked = asked.header("content-type", "application/json");
    let body = body.map_or_else(Body::empty, |body| Body::from(body.to_string()));
    asked.body(body).unwrap()
}

#[tokio::test]
async fn a_claim_code_is_refused_to_who_is_no_administrator_any_more() {
    let desk = Desk::open("judged-code").await;
    let path = format!("/discord-import/people/{}/claim-code", desk.copied);
    let asked = asking("POST", &path, None);
    let said = desk.while_demoted(&desk.keeper.token, asked).await;
    assert_eq!(said, StatusCode::FORBIDDEN);
    let codes = "SELECT COUNT(*) FROM discord_claim_codes";
    assert_eq!(desk.count(codes).await, 0);
}

#[tokio::test]
async fn a_code_dies_with_the_rank_of_whoever_made_it_even_while_it_is_used() {
    let desk = Desk::open("judged-claim").await;
    let path = format!("/discord-import/people/{}/claim-code", desk.copied);
    let made = desk.ok((&desk.keeper.token, "POST", &path, None)).await;
    let asked = asking(
        "POST",
        "/me/discord-claim",
        Some(json!({"code": made["code"]})),
    );
    let said = desk.while_demoted(&desk.app.member.token, asked).await;
    assert_eq!(said, StatusCode::NOT_FOUND);
    let vouched = "SELECT COUNT(*) FROM discord_vouched";
    assert_eq!(desk.count(vouched).await, 0);
}

#[tokio::test]
async fn nobody_from_discord_is_removed_by_who_is_no_administrator_any_more() {
    let desk = Desk::open("judged-erase").await;
    let path = format!("/discord-import/people/{}", desk.copied);
    let asked = asking("DELETE", &path, None);
    let said = desk.while_demoted(&desk.keeper.token, asked).await;
    assert_eq!(said, StatusCode::FORBIDDEN);
    let blocked = "SELECT COUNT(*) FROM imported_people_blocked";
    assert_eq!(desk.count(blocked).await, 0);
}

#[tokio::test]
async fn nobody_is_silenced_by_who_may_not_any_more() {
    let desk = Desk::open("judged-silence").await;
    let path = format!("/members/{}/voice-silence", desk.app.member.id);
    let body = json!({"muted": true, "deafened": false});
    let asked = asking("PUT", &path, Some(body));
    let said = desk.while_demoted(&desk.keeper.token, asked).await;
    assert_eq!(said, StatusCode::FORBIDDEN);
    let silences = "SELECT COUNT(*) FROM voice_silences";
    assert_eq!(desk.count(silences).await, 0);
}

/// What the cases of a thread and of reactions are about.
struct Places {
    /// Writing here takes the keeper's role.
    channel: String,
    thread: String,
    message: Uuid,
}

impl Places {
    fn thread(&self) -> ChannelId {
        ChannelId(self.thread.parse().unwrap())
    }
}

impl Desk {
    async fn places(&self) -> Places {
        let admin = self.app.admin.token.as_str();
        let channel = self.app.create_channel("desk").await;
        let everyone = self.app.store.everyone_role_id().await.unwrap().unwrap();
        let path = format!("/channels/{channel}/overwrites/role/{everyone}");
        let quiet = json!({"allow": 0, "deny": Permissions::SEND_MESSAGES.bits()});
        self.ok((admin, "PUT", &path, Some(quiet))).await;
        let thread = Uuid::now_v7().to_string();
        let path = format!("/channels/{channel}/private-threads");
        let new = json!({"id": thread, "name": "ticket", "invitable": false});
        self.ok((admin, "POST", &path, Some(new))).await;
        let path = format!("/channels/{thread}/thread-members/{}", self.app.member.id);
        self.ok((admin, "PUT", &path, None)).await;
        let message = Uuid::now_v7();
        let path = format!("/channels/{channel}/messages");
        let body = json!({"id": message, "content": "words"});
        self.ok((admin, "POST", &path, Some(body))).await;
        let path = format!("/messages/{message}/reactions/%F0%9F%91%8D");
        self.ok((admin, "PUT", &path, None)).await;
        Places {
            channel,
            thread,
            message,
        }
    }
}

#[tokio::test]
async fn threads_and_reactions_are_judged_in_the_turn() {
    let mut allowed = Vec::new();
    for index in 0..5 {
        let desk = Desk::open("judged-threads").await;
        let at = desk.places().await;
        let thread = format!("/channels/{}", at.thread);
        let (inside, outside) = (desk.app.member.id, desk.app.store.create_user("mia", "Mia"));
        let outside = outside.await.unwrap().id;
        let new = json!({"id": Uuid::now_v7(), "name": "late"});
        let (method, path, body) = [
            (
                "PUT",
                format!("{thread}/thread-lock"),
                Some(json!({"locked": true})),
            ),
            ("PUT", format!("{thread}/thread-members/{outside}"), None),
            ("DELETE", format!("{thread}/thread-members/{inside}"), None),
            (
                "POST",
                format!("/channels/{}/private-threads", at.channel),
                Some(new),
            ),
            (
                "DELETE",
                format!("/messages/{}/reactions", at.message),
                None,
            ),
        ]
        .into_iter()
        .nth(index)
        .unwrap();
        let asked = asking(method, &path, body);
        let said = desk.while_demoted(&desk.keeper.token, asked).await;
        if said != StatusCode::FORBIDDEN {
            allowed.push(format!("{method} {path} {said}"));
        }
    }
    assert!(allowed.is_empty(), "judged before the turn: {allowed:#?}");
}

#[tokio::test]
async fn a_mention_of_who_is_in_the_thread_waits_for_no_turn() {
    let desk = Desk::open("judged-mention").await;
    let thread = desk.places().await.thread();
    let state = state(desk.app.store.clone());
    let inside = [desk.app.member.id, desk.app.admin.id];
    let held = desk.app.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let brought = bring_in(&state, desk.keeper.id, thread, &inside);
    let done = tokio::time::timeout(Duration::from_secs(2), brought).await;
    assert!(done.is_ok(), "it queued to write");
    drop(held);
}

#[tokio::test]
async fn a_mention_lets_nobody_in_for_who_may_not_any_more() {
    let desk = Desk::open("judged-mention-late").await;
    let thread = desk.places().await.thread();
    let state = state(desk.app.store.clone());
    let mia = desk.app.store.create_user("mia", "Mia").await.unwrap().id;
    let members = "SELECT COUNT(*) FROM thread_members WHERE left_at IS NULL";
    let before = desk.count(members).await;

    let (keeper, late) = (desk.keeper.id, state.clone());
    let brought = async move { bring_in(&late, keeper, thread, &[mia]).await };
    desk.demoted_during(brought).await;
    assert_eq!(desk.count(members).await, before);

    bring_in(&state, desk.app.admin.id, thread, &[mia]).await;
    assert_eq!(desk.count(members).await, before + 1);
}

#[tokio::test]
async fn a_webhook_keeps_its_picture_when_another_is_refused() {
    for refused in ["POST", "DELETE"] {
        keeps_its_picture("webhook avatar", refused).await;
    }
}

#[tokio::test]
async fn a_bot_keeps_its_picture_when_another_is_refused() {
    for refused in ["POST", "DELETE"] {
        keeps_its_picture("bot avatar", refused).await;
    }
}

#[tokio::test]
async fn a_bot_keeps_its_banner_when_another_is_refused() {
    for refused in ["POST", "DELETE"] {
        keeps_its_picture("bot banner", refused).await;
    }
}

#[tokio::test]
async fn a_bot_keeps_its_call_tile_picture_when_another_is_refused() {
    for refused in ["POST", "DELETE"] {
        keeps_its_picture("bot call-tile-picture", refused).await;
    }
}

/// A picture that is there already, and where to change it.
struct Picture {
    path: String,
    look: String,
    account: UserId,
}

impl Desk {
    /// Gives a webhook or a bot its first picture, as the keeper.
    async fn picture(&mut self, kind: &str) -> Picture {
        let (whose, look) = kind.split_once(' ').unwrap();
        let admin = self.app.admin.token.clone();
        let (path, account) = match whose {
            "webhook" => {
                let channel = self.app.general_channel().await;
                let new = json!({"channel_id": channel, "label": "sonarr"});
                self.ok((&admin, "POST", "/webhooks", Some(new))).await;
                let listed = self.ok((&admin, "GET", "/webhooks", None)).await;
                let (id, account) = (&listed[0]["id"], &listed[0]["user_id"]);
                let path = format!("/webhooks/{}/{look}", id.as_str().unwrap());
                (path, UserId(account.as_str().unwrap().parse().unwrap()))
            }
            _ => {
                // Only a person may change a bot.
                let person = Account {
                    id: self.app.member.id,
                    token: self.app.member.token.clone(),
                };
                let moved = sqlx::query("UPDATE member_roles SET user_id = ? WHERE user_id = ?")
                    .bind(person.id)
                    .bind(self.keeper.id);
                moved.execute(&self.app.pool).await.unwrap();
                let bot = std::mem::replace(&mut self.keeper, person);
                (format!("/bots/{}/{look}", bot.id), bot.id)
            }
        };
        let look = look.to_owned();
        let picture = Picture {
            path,
            look,
            account,
        };
        let first = self.changing(&picture, "POST", b"first");
        let done = self.app.router.clone().oneshot(first).await.unwrap();
        assert_eq!(done.status(), StatusCode::OK, "{kind}");
        picture
    }

    fn changing(&self, picture: &Picture, method: &str, words: &[u8]) -> Request<Body> {
        let asked = Request::builder().method(method).uri(&picture.path);
        let asked = asked.header("authorization", format!("Bearer {}", self.keeper.token));
        asked.body(Body::from(png(16, 16, words))).unwrap()
    }

    async fn shown(&self, picture: &Picture) -> Vec<u8> {
        let path = format!("/users/{}/{}", picture.account, picture.look);
        let asked = Request::builder().uri(path);
        let admin = format!("Bearer {}", self.app.admin.token);
        let asked = asked.header("authorization", admin);
        let asked = asked.body(Body::empty()).unwrap();
        let said = self.app.router.clone().oneshot(asked).await.unwrap();
        assert_eq!(said.status(), StatusCode::OK);
        let bytes = to_bytes(said.into_body(), usize::MAX).await.unwrap();
        bytes.to_vec()
    }
}

async fn keeps_its_picture(kind: &str, refused: &str) {
    let mut desk = Desk::open("judged-picture").await;
    let picture = desk.picture(kind).await;
    let before = desk.shown(&picture).await;
    let while_it_waits = async {
        tokio::time::sleep(Duration::from_millis(300)).await;
        desk.shown(&picture).await
    };
    let asked = desk.changing(&picture, refused, b"second");
    let said = desk.while_demoted(&desk.keeper.token, asked);
    let (said, meanwhile) = tokio::join!(said, while_it_waits);
    assert_eq!(said, StatusCode::FORBIDDEN, "{kind}");
    assert_eq!(meanwhile, before, "{kind}: shown before it was allowed");
    assert_eq!(desk.shown(&picture).await, before, "{kind}");
}

/// The one thread for files is taken while a new picture waits for its turn, so whatever is done
/// with files after that stands still where a reader could see it.
#[test]
fn a_new_version_never_shows_the_picture_from_before() {
    let one_thread = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .max_blocking_threads(1)
        .build()
        .unwrap();
    one_thread.block_on(async {
        for (kind, column) in [
            ("webhook avatar", "avatar_updated_at"),
            ("bot avatar", "avatar_updated_at"),
            ("bot banner", "banner_updated_at"),
            ("bot call-tile-picture", "call_tile_picture_updated_at"),
        ] {
            has_its_file_first(kind, column).await;
        }
    });
}

async fn has_its_file_first(kind: &str, column: &str) {
    let mut desk = Desk::open("judged-version").await;
    let picture = desk.picture(kind).await;
    let version = format!("SELECT {column} FROM users WHERE id = ?");
    let version = async || -> i64 {
        let asked = sqlx::query_scalar(sqlx::AssertSqlSafe(version.clone()));
        let asked = asked.bind(picture.account).fetch_one(&desk.app.pool);
        asked.await.unwrap()
    };
    let first = version().await;
    let before = desk.shown(&picture).await;

    let held = desk.app.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let asked = desk.changing(&picture, "POST", b"second");
    let change = tokio::spawn(desk.app.router.clone().oneshot(asked));
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert_eq!(desk.shown(&picture).await, before, "{kind}: while it waits");
    let (let_go, until) = std::sync::mpsc::channel::<()>();
    let files = tokio::task::spawn_blocking(move || until.recv().ok());
    held.commit().await.unwrap();
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert_eq!(version().await, first, "{kind}: a version without its file");
    drop(let_go);
    files.await.unwrap();

    assert_eq!(change.await.unwrap().unwrap().status(), StatusCode::OK);
    assert!(version().await > first, "{kind}");
    assert_ne!(desk.shown(&picture).await, before, "{kind}: right after it");
}
