// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private threads: seen by their members, and only with the channel they are under.

use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use crate::support::app::{TestApp, register_account};

const VIEW: i64 = Permissions::VIEW_CHANNEL.bits();
const SEND: i64 = Permissions::SEND_MESSAGES.bits();
const MANAGE: i64 = Permissions::MANAGE_CHANNELS.bits();
const ROLES: i64 = Permissions::MANAGE_ROLES.bits();

pub struct Desk {
    pub app: TestApp,
    pub under: String,
    pub thread: String,
}

pub fn id(text: &str) -> ChannelId {
    ChannelId(Uuid::parse_str(text).unwrap())
}

impl Desk {
    pub async fn open(name: &str) -> Self {
        Self::open_in(TestApp::start(name).await).await
    }

    pub async fn open_in(app: TestApp) -> Self {
        let under = app.create_channel("desk").await;
        let mut desk = Self {
            app,
            under,
            thread: String::new(),
        };
        let token = desk.app.admin.token.clone();
        let (status, made) = desk.start(&token, Uuid::now_v7()).await;
        assert_eq!(status, 200, "{made}");
        assert_eq!(made["private_under"], desk.under);
        desk.thread = made["id"].as_str().unwrap().to_owned();
        desk
    }

    pub async fn start(&self, token: &str, id: Uuid) -> (u16, Value) {
        let path = format!("/channels/{}/private-threads", self.under);
        let body = json!({"id": id, "name": "ticket", "invitable": false});
        self.ask(token, "POST", &path, Some(body)).await
    }

    pub async fn ask(
        &self,
        token: &str,
        method: &str,
        path: &str,
        body: Option<Value>,
    ) -> (u16, Value) {
        let (status, said) = self.app.call(method, path, token, body).await;
        (status.as_u16(), said)
    }

    pub async fn member(&self, by: &str, method: &str, who: UserId) -> u16 {
        let path = format!("/channels/{}/thread-members/{who}", self.thread);
        self.ask(by, method, &path, None).await.0
    }

    /// Sets a row of the member's in the channel above.
    pub async fn above(&self, who: UserId, allow: i64, deny: i64) {
        let path = format!("/channels/{}/overwrites/member/{who}", self.under);
        let row = json!({"allow": allow, "deny": deny});
        let admin = &self.app.admin.token;
        assert_eq!(self.ask(admin, "PUT", &path, Some(row)).await.0, 204);
    }

    /// The rights in the thread, once every way of working them out has given the same.
    async fn held(&self, who: UserId) -> Permissions {
        let (store, thread) = (&self.app.store, id(&self.thread));
        let held = store.permissions_in_channel(who, thread).await.unwrap();
        let many = [thread, id(&self.under)];
        let batch = store.permissions_in_channels(who, &many).await.unwrap();
        assert_eq!(batch[&thread], held, "batch");
        let sees = held.contains(Permissions::VIEW_CHANNEL);
        let viewers = store.viewers_among(thread, &[who]).await.unwrap();
        assert_eq!(!viewers.is_empty(), sees, "viewers_among");
        let list = store.visible_channels_with_permissions(who).await.unwrap();
        let listed = list.iter().find(|(channel, ..)| channel.id == thread);
        let listed = listed.map(|(_, held, ..)| *held);
        assert_eq!(listed, sees.then_some(held), "list");
        let all = store.list_channels().await.unwrap();
        let shared = store.shared_overwrites(&all).await.unwrap();
        let shared = store.visible_among(who, &shared).await.unwrap();
        assert_eq!(shared.contains(&thread), sees, "shared");
        assert!(store.channel_restricted(thread).await.unwrap());
        let above = store.permissions_in_channel(who, id(&self.under)).await;
        assert!(above.unwrap().contains(held), "more than in the channel");
        held
    }
}

#[tokio::test]
async fn members_have_the_rights_of_the_channel_above_and_nobody_else_any() {
    let desk = Desk::open("private-thread-rights").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    assert_eq!(desk.held(member.id).await, Permissions::NONE);
    let path = format!("/channels/{}/messages", desk.thread);
    assert_eq!(desk.ask(&member.token, "GET", &path, None).await.0, 403);
    // Nobody lets themselves in.
    assert_eq!(desk.member(&member.token, "PUT", member.id).await, 403);

    assert_eq!(desk.member(&admin.token, "PUT", member.id).await, 204);
    let above = desk
        .app
        .store
        .permissions_in_channel(member.id, id(&desk.under));
    assert_eq!(desk.held(member.id).await, above.await.unwrap());
    // It has no rows of its own to say otherwise, and takes none.
    let row = format!("/channels/{}/overwrites/member/{}", desk.thread, member.id);
    let more = Some(json!({"allow": MANAGE, "deny": 0}));
    assert_eq!(desk.ask(&admin.token, "PUT", &row, more).await.0, 409);
    desk.above(member.id, 0, SEND).await;
    let held = desk.held(member.id).await;
    assert!(held.contains(Permissions::VIEW_CHANNEL));
    assert!(!held.contains(Permissions::SEND_MESSAGES));

    desk.above(member.id, 0, VIEW).await;
    assert_eq!(desk.held(member.id).await, Permissions::NONE);
    let people = format!("/channels/{}/thread-members", desk.thread);
    let (_, listed) = desk.ask(&admin.token, "GET", &people, None).await;
    assert_eq!(listed.as_array().unwrap().len(), 1);
    // One who lost sight of the channel can still be taken out for good.
    assert_eq!(desk.member(&admin.token, "DELETE", member.id).await, 204);
    desk.above(member.id, 0, 0).await;
    assert_eq!(desk.held(member.id).await, Permissions::NONE);
}

#[tokio::test]
async fn who_manages_channels_above_sees_it_and_who_does_not_see_the_channel_never() {
    let desk = Desk::open("private-thread-manager").await;
    let member = &desk.app.member;
    desk.above(member.id, MANAGE, 0).await;
    assert!(
        desk.held(member.id)
            .await
            .contains(Permissions::VIEW_CHANNEL)
    );
    desk.above(member.id, MANAGE, VIEW).await;
    assert_eq!(desk.held(member.id).await, Permissions::NONE);
    let admin = &desk.app.admin.token;
    assert_eq!(desk.member(admin, "PUT", member.id).await, 404);
}

#[tokio::test]
async fn leaving_twice_answers_the_same_and_only_who_was_in_it() {
    let desk = Desk::open("private-thread-leave").await;
    let (admin, member) = (&desk.app.admin.token, &desk.app.member);
    assert_eq!(desk.member(&member.token, "DELETE", member.id).await, 403);
    assert_eq!(desk.member(admin, "PUT", member.id).await, 204);
    for _ in 0..2 {
        assert_eq!(desk.member(&member.token, "DELETE", member.id).await, 204);
    }
    assert_eq!(desk.held(member.id).await, Permissions::NONE);
    assert_eq!(desk.member(admin, "PUT", member.id).await, 204);
    assert!(
        desk.held(member.id)
            .await
            .contains(Permissions::VIEW_CHANNEL)
    );
}

#[tokio::test]
async fn it_goes_with_the_channel_above() {
    let desk = Desk::open("private-thread-parent").await;
    let (admin, member) = (&desk.app.admin.token, &desk.app.member);
    assert_eq!(desk.member(admin, "PUT", member.id).await, 204);
    let path = format!("/channels/{}", desk.under);
    assert_eq!(desk.ask(admin, "DELETE", &path, None).await.0, 204);
    assert_eq!(desk.held_after(member.id).await, Permissions::NONE);
    let store = &desk.app.store;
    assert!(store.channel(id(&desk.thread)).await.unwrap().is_none());
    // Whoever saw it is told that it is gone.
    let seen = store.viewed_channel_before_delete(member.id, id(&desk.thread));
    assert!(seen.await.unwrap());
}

impl Desk {
    async fn held_after(&self, who: UserId) -> Permissions {
        let held = self.app.store.permissions_in_channel(who, id(&self.thread));
        held.await.unwrap()
    }
}

#[tokio::test]
async fn a_private_thread_does_not_keep_the_last_channel_deletable() {
    let desk = Desk::open("private-thread-last").await;
    let admin = &desk.app.admin.token;
    let general = desk.app.general_channel().await;
    let path = format!("/channels/{general}");
    assert_eq!(desk.ask(admin, "DELETE", &path, None).await.0, 204);
    let path = format!("/channels/{}", desk.under);
    assert_eq!(desk.ask(admin, "DELETE", &path, None).await.0, 409);
}

#[tokio::test]
async fn starting_one_takes_every_right_and_a_text_channel() {
    let desk = Desk::open("private-thread-start").await;
    let (admin, member) = (&desk.app.admin, &desk.app.member);
    for allow in [0, MANAGE, ROLES] {
        desk.above(member.id, allow, 0).await;
        assert_eq!(desk.start(&member.token, Uuid::now_v7()).await.0, 403);
    }
    desk.above(member.id, MANAGE | ROLES, SEND).await;
    assert_eq!(desk.start(&member.token, Uuid::now_v7()).await.0, 403);
    desk.above(member.id, MANAGE | ROLES, 0).await;
    let key = Uuid::now_v7();
    let (first, second) = (
        desk.start(&member.token, key).await,
        desk.start(&member.token, key).await,
    );
    assert_eq!((first.0, &first.1["id"]), (200, &second.1["id"]));
    // The id of another channel starts nothing.
    let taken = Uuid::parse_str(&desk.under).unwrap();
    assert_eq!(desk.start(&admin.token, taken).await.0, 409);
    let path = format!("/channels/{}/private-threads", desk.thread);
    let body = Some(json!({"id": Uuid::now_v7(), "name": "nested"}));
    assert_eq!(desk.ask(&admin.token, "POST", &path, body).await.0, 400);
}

#[tokio::test]
async fn who_may_bring_in_others_depends_on_the_thread() {
    let desk = Desk::open("private-thread-invite").await;
    let (admin, member) = (&desk.app.admin.token, &desk.app.member);
    let other = register_account(&desk.app.store, "other").await;
    assert_eq!(desk.member(admin, "PUT", member.id).await, 204);
    assert_eq!(desk.member(&member.token, "PUT", other.id).await, 403);
    let lock = format!("/channels/{}/thread-lock", desk.thread);
    let open = Some(json!({"locked": false, "invitable": true}));
    assert_eq!(
        desk.ask(&member.token, "PUT", &lock, open.clone()).await.0,
        403
    );
    assert_eq!(desk.ask(admin, "PUT", &lock, open).await.0, 204);
    assert_eq!(desk.member(&member.token, "PUT", other.id).await, 204);
    assert_eq!(desk.member(&member.token, "DELETE", other.id).await, 403);
    let shut = Some(json!({"locked": true}));
    assert_eq!(desk.ask(admin, "PUT", &lock, shut).await.0, 204);
    let held = desk.held(member.id).await;
    assert!(!held.contains(Permissions::SEND_MESSAGES));
    let (status, stands) = desk.ask(&member.token, "GET", &lock, None).await;
    assert_eq!(status, 200);
    let expected = json!({"locked": true, "invitable": true, "may_invite": false});
    assert_eq!(stands, expected);
    let outsider = register_account(&desk.app.store, "outsider").await;
    assert_eq!(desk.ask(&outsider.token, "GET", &lock, None).await.0, 403);
    let plain = format!("/channels/{}/thread-lock", desk.under);
    assert_eq!(desk.ask(admin, "GET", &plain, None).await.0, 400);
}

#[tokio::test]
async fn a_message_in_it_opens_no_thread_and_a_kick_ends_the_membership() {
    let desk = Desk::open("private-thread-kick").await;
    let (admin, member) = (&desk.app.admin.token, &desk.app.member);
    let message = Uuid::now_v7();
    let path = format!("/channels/{}/messages", desk.thread);
    let body = Some(json!({"id": message, "content": "hello"}));
    assert_eq!(desk.ask(admin, "POST", &path, body).await.0, 200);
    let nested = format!("{path}/{message}/thread");
    assert_eq!(desk.ask(admin, "POST", &nested, None).await.0, 400);
    assert_eq!(desk.member(admin, "PUT", member.id).await, 204);
    let kick = format!("/members/{}/removal", member.id);
    let (status, said) = desk
        .ask(admin, "PUT", &kick, Some(json!({"may_return": true})))
        .await;
    assert!(status < 300, "{status} {said}");
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM thread_members WHERE user_id = ?")
        .bind(member.id)
        .fetch_one(&desk.app.pool)
        .await
        .unwrap();
    assert_eq!(left, 0);
}
