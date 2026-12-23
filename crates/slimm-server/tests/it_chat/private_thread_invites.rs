// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may let somebody into a private thread, and who may be let in.

use serde_json::json;
use slimm_server::permissions::Permissions;
use uuid::Uuid;

use super::private_threads::Desk;
use crate::support::app::register_account;

const VIEW: i64 = Permissions::VIEW_CHANNEL.bits();
const SEND: i64 = Permissions::SEND_MESSAGES.bits();
const MANAGE: i64 = Permissions::MANAGE_CHANNELS.bits();

/// Whether the thread tells `token` that they may let somebody in.
async fn told(desk: &Desk, token: &str) -> bool {
    let path = format!("/channels/{}/thread-lock", desk.thread);
    let (status, lock) = desk.ask(token, "GET", &path, None).await;
    assert_eq!(status, 200, "{lock}");
    lock["may_invite"].as_bool().unwrap()
}

#[tokio::test]
async fn its_maker_lets_in_others_for_as_long_as_they_write_there() {
    let mut desk = Desk::open("private-invite-maker").await;
    let (token, bot) = desk.bot(VIEW | SEND).await;
    let (_, made) = desk.start(&token, Uuid::now_v7()).await;
    desk.thread = made["id"].as_str().unwrap().to_owned();
    let member = &desk.app.member;
    let other = register_account(&desk.app.store, "other").await;
    assert_eq!(desk.member(&token, "PUT", member.id).await, 204);
    // Only its maker and managers, as it was started.
    assert!(!told(&desk, &member.token).await);
    assert_eq!(desk.member(&member.token, "PUT", other.id).await, 403);
    desk.above(bot, 0, SEND).await;
    assert!(!told(&desk, &token).await);
    assert_eq!(desk.member(&token, "PUT", other.id).await, 403);
    desk.above(bot, 0, 0).await;
    assert!(told(&desk, &token).await);
    assert_eq!(desk.member(&token, "PUT", other.id).await, 204);
}

#[tokio::test]
async fn where_everybody_may_invite_it_still_takes_writing_there() {
    let desk = Desk::open("private-invite-open").await;
    let (admin, member) = (&desk.app.admin.token, &desk.app.member);
    let other = register_account(&desk.app.store, "other").await;
    assert_eq!(desk.member(admin, "PUT", member.id).await, 204);
    let lock = format!("/channels/{}/thread-lock", desk.thread);
    let open = Some(json!({"locked": false, "invitable": true}));
    assert_eq!(desk.ask(admin, "PUT", &lock, open).await.0, 204);
    assert!(told(&desk, &member.token).await);
    desk.above(member.id, 0, SEND).await;
    assert!(!told(&desk, &member.token).await);
    assert_eq!(desk.member(&member.token, "PUT", other.id).await, 403);
    // Whoever manages channels there needs neither to write nor to be in it.
    desk.above(member.id, MANAGE, SEND).await;
    assert_eq!(desk.member(admin, "DELETE", member.id).await, 204);
    assert!(told(&desk, &member.token).await);
    assert_eq!(desk.member(&member.token, "PUT", other.id).await, 204);
}

#[tokio::test]
async fn only_a_member_who_sees_the_channel_is_let_in() {
    let desk = Desk::open("private-invite-whom").await;
    let admin = &desk.app.admin.token;
    let blind = register_account(&desk.app.store, "blind").await;
    desk.above(blind.id, 0, VIEW).await;
    assert_eq!(desk.member(admin, "PUT", blind.id).await, 404);
    desk.above(blind.id, 0, 0).await;
    assert_eq!(desk.member(admin, "PUT", blind.id).await, 204);

    let gone = register_account(&desk.app.store, "gone").await;
    let kick = format!("/members/{}/removal", gone.id);
    let again = Some(json!({"may_return": true}));
    assert!(desk.ask(admin, "PUT", &kick, again).await.0 < 300);
    assert_eq!(desk.member(admin, "PUT", gone.id).await, 404);
}
