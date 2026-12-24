// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a message in a private thread wakes: its members and whoever is mentioned, and nobody who
//! muted the channel it is under.

use slimm_server::ids::{ChannelId, UserId};
use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;
use slimm_server::store::{NewPrivateThread, PushRegistration};
use uuid::Uuid;

use crate::support::app::{Account, TestApp, register_account};
use crate::support::wake_recipients;

struct Desk {
    app: TestApp,
    under: ChannelId,
    thread: ChannelId,
}

impl Desk {
    async fn open(name: &str) -> Self {
        let app = TestApp::start(name).await;
        let under = ChannelId(Uuid::parse_str(&app.create_channel("desk").await).unwrap());
        let thread = ChannelId::generate();
        let new = NewPrivateThread {
            id: thread,
            under,
            name: "ticket",
            slow_mode_seconds: 0,
            by: app.admin.id,
            invitable: true,
        };
        let turn = app.store.turn().await.unwrap();
        app.store.start_private_thread(turn, new).await.unwrap();
        Self { app, under, thread }
    }

    async fn with_phone(&self, who: &Account) {
        let store = &self.app.store;
        let ctx = store.authenticate(&who.token).await.unwrap().unwrap();
        let phone = PushRegistration {
            platform: "ios",
            push_token: &who.token,
            voip_push_token: None,
            push_public_key: &[7; 32],
            include_content: Some(false),
            include_content_chosen: true,
        };
        store
            .register_push(who.id, ctx.device_id, phone)
            .await
            .unwrap();
    }

    async fn wakes(&self, who: UserId, text: &str) -> bool {
        let woken = wake_recipients(&self.app.store, self.thread, self.app.admin.id, text);
        woken.await.unwrap().contains(&who)
    }
}

#[tokio::test]
async fn its_members_are_woken_unless_they_muted_the_channel() {
    let desk = Desk::open("private-push-member").await;
    let (store, member) = (&desk.app.store, &desk.app.member);
    desk.with_phone(member).await;
    assert!(!desk.wakes(member.id, "words").await, "not in it");
    let turn = store.turn().await.unwrap();
    store
        .join_thread(turn, desk.thread, member.id)
        .await
        .unwrap();
    assert!(desk.wakes(member.id, "words").await);
    let mute = NotificationPreference::Nothing;
    store
        .set_channel_notification_preference(member.id, desk.under, mute)
        .await
        .unwrap();
    assert!(!desk.wakes(member.id, "words").await);
}

#[tokio::test]
async fn who_only_manages_the_channel_is_woken_by_a_mention_alone() {
    let desk = Desk::open("private-push-manager").await;
    let role = desk
        .app
        .create_role("keepers", Permissions::MANAGE_CHANNELS.bits())
        .await;
    let keeper = register_account(&desk.app.store, "keeper").await;
    let path = format!("/members/{}/roles/{role}", keeper.id);
    let admin = &desk.app.admin.token;
    let given = desk.app.call("PUT", &path, admin, None).await;
    assert!(given.0.is_success());
    desk.with_phone(&keeper).await;
    assert!(!desk.wakes(keeper.id, "words").await);
    assert!(desk.wakes(keeper.id, "hello @keeper").await);
}
