// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Locked threads, and joining and leaving one.

use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use crate::support::app::TestApp;

struct Thread {
    app: TestApp,
    channel: String,
    id: String,
}

impl Thread {
    /// Hangs off a message of the owner's.
    async fn open(name: &str) -> Self {
        let app = TestApp::start(name).await;
        let channel = app.general_channel().await;
        let message = Uuid::now_v7();
        let path = format!("/channels/{channel}/messages");
        let body = json!({"id": message, "content": "topic"});
        let (status, said) = app.call("POST", &path, &app.admin.token, Some(body)).await;
        assert!(status.is_success(), "{said}");
        let path = format!("{path}/{message}/thread");
        let (_, made) = app.call("POST", &path, &app.admin.token, None).await;
        let id = made["id"].as_str().unwrap().to_owned();
        Self { app, channel, id }
    }

    async fn ask(&self, token: &str, method: &str, rest: &str, body: Option<Value>) -> u16 {
        let path = format!("/channels/{}/{rest}", self.id);
        self.app.call(method, &path, token, body).await.0.as_u16()
    }

    async fn write(&self, token: &str) -> u16 {
        let body = json!({"id": Uuid::now_v7(), "content": "reply"});
        self.ask(token, "POST", "messages", Some(body)).await
    }

    async fn people(&self) -> Vec<String> {
        let path = format!("/channels/{}/thread-members", self.id);
        let (_, said) = self
            .app
            .call("GET", &path, &self.app.admin.token, None)
            .await;
        let ids = said.as_array().unwrap().iter();
        ids.map(|one| one["user_id"].as_str().unwrap().to_owned())
            .collect()
    }
}

#[tokio::test]
async fn a_locked_thread_takes_messages_from_managers_only() {
    let thread = Thread::open("thread-lock").await;
    let (admin, member) = (&thread.app.admin, &thread.app.member);
    let lock = |locked: bool| Some(json!({"locked": locked}));
    let denied = thread
        .ask(&member.token, "PUT", "thread-lock", lock(true))
        .await;
    assert_eq!(denied, 403);
    // Refused for one part, it is not done in the other.
    let private_only = Some(json!({"locked": true, "invitable": true}));
    let refused = thread.ask(&admin.token, "PUT", "thread-lock", private_only);
    assert_eq!(refused.await, 400);
    assert_eq!(thread.write(&member.token).await, 200);
    assert_eq!(
        thread
            .ask(&admin.token, "PUT", "thread-lock", lock(true))
            .await,
        204
    );
    assert_eq!(thread.write(&member.token).await, 403);
    assert_eq!(thread.write(&admin.token).await, 200);
    // Every way the rights are worked out agrees, and only about the thread.
    let store = &thread.app.store;
    let id = |text: &str| slimm_server::ids::ChannelId(Uuid::parse_str(text).unwrap());
    let both = [id(&thread.id), id(&thread.channel)];
    let held = store
        .permissions_in_channels(member.id, &both)
        .await
        .unwrap();
    assert!(!held[&both[0]].contains(Permissions::SEND_MESSAGES));
    assert!(held[&both[0]].contains(Permissions::VIEW_CHANNEL));
    assert!(held[&both[1]].contains(Permissions::SEND_MESSAGES));
    assert_eq!(
        thread
            .ask(&admin.token, "PUT", "thread-lock", lock(false))
            .await,
        204
    );
    assert_eq!(thread.write(&member.token).await, 200);
}

#[tokio::test]
async fn people_come_into_a_thread_and_leave_it() {
    let thread = Thread::open("thread-members").await;
    let (admin, member) = (&thread.app.admin, &thread.app.member);
    let own = format!("thread-members/{}", member.id);
    assert_eq!(thread.people().await, [admin.id.to_string()]);
    assert_eq!(thread.ask(&member.token, "PUT", &own, None).await, 204);
    assert_eq!(thread.people().await.len(), 2);
    let other = format!("thread-members/{}", admin.id);
    assert_eq!(thread.ask(&member.token, "DELETE", &other, None).await, 403);
    assert_eq!(thread.ask(&member.token, "DELETE", &own, None).await, 204);
    assert_eq!(thread.people().await, [admin.id.to_string()]);
    assert_eq!(thread.ask(&member.token, "DELETE", &own, None).await, 204);
    tokio::time::sleep(std::time::Duration::from_millis(3)).await;
    assert_eq!(thread.write(&member.token).await, 200);
    assert_eq!(thread.people().await.len(), 2);
    let nobody = format!("thread-members/{}", Uuid::now_v7());
    assert_eq!(thread.ask(&member.token, "PUT", &nobody, None).await, 404);
    assert_eq!(thread.ask(&admin.token, "DELETE", &nobody, None).await, 404);
}

#[tokio::test]
async fn a_thread_out_of_sight_says_nothing() {
    let thread = Thread::open("thread-care-hidden").await;
    let admin = &thread.app.admin.token;
    let everyone = thread.app.store.everyone_role_id().await.unwrap().unwrap();
    let path = format!("/channels/{}/overwrites/role/{everyone}", thread.channel);
    let body = json!({"allow": 0, "deny": Permissions::VIEW_CHANNEL.bits()});
    let (status, said) = thread.app.call("PUT", &path, admin, Some(body)).await;
    assert!(status.is_success(), "{said}");
    let member = &thread.app.member;
    let own = format!("thread-members/{}", member.id);
    let locked = Some(json!({"locked": true}));
    for (method, rest, body) in [
        ("GET", "thread-members", None),
        ("PUT", own.as_str(), None),
        ("DELETE", own.as_str(), None),
        ("PUT", "thread-lock", locked),
    ] {
        assert_eq!(thread.ask(&member.token, method, rest, body).await, 403);
    }
    // Nor can somebody be brought in who does not see it, and a channel is no thread.
    assert_eq!(thread.ask(admin, "PUT", &own, None).await, 404);
    let path = format!("/channels/{}/thread-members", thread.channel);
    let (status, _) = thread.app.call("GET", &path, admin, None).await;
    assert_eq!(status, 400);
}
