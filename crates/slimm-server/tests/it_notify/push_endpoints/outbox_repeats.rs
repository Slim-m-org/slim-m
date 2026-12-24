// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A push the relay asks for again a second later is made from the message as it is by then.

use slimm_server::ids::MessageId;
use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;

use crate::push_endpoints::harness::{WAIT_TIMEOUT, register_push, wait_until};
use crate::push_endpoints::outbox::{World, world, world_with_bursts_of};

/// Sent, and refused with the wish to be asked again in a second.
async fn sent_and_refused(world: &World, content: &str) -> MessageId {
    world.relay.refuse_next_call(429, Some(1));
    let id = world.send(content).await;
    assert!(wait_until(|| world.relay.attempt_count() == 1, WAIT_TIMEOUT).await);
    id
}

async fn nobody_is_asked_again(world: &World) {
    world.settles().await;
    assert_eq!(world.relay.attempt_count(), 1);
}

#[tokio::test]
async fn an_edited_message_says_its_new_text() {
    let world = world().await;
    world.wants_text().await;
    let id = sent_and_refused(&world, "Secret").await;
    let edited = world.store().edit_message(id, "Tea?", world.alice.1);
    edited.await.unwrap();
    world.settles().await;
    assert_eq!(world.relay.attempt_count(), 2);
    let pushed = world.relay.all_messages();
    let [pushed] = pushed.as_slice() else {
        panic!("{pushed:?}");
    };
    assert_eq!(world.opened(pushed)["body"], "Tea?");
}

/// Bob only wants mentions, and the edit takes his away.
#[tokio::test]
async fn an_edit_that_names_nobody_any_more_wakes_nobody() {
    let world = world().await;
    only_mentions(&world).await;
    let id = sent_and_refused(&world, "@bob Tea?").await;
    let edited = world.store().edit_message(id, "Tea?", world.alice.1);
    edited.await.unwrap();
    nobody_is_asked_again(&world).await;
}

#[tokio::test]
async fn a_deleted_message_wakes_nobody() {
    let world = world().await;
    let id = sent_and_refused(&world, "Secret").await;
    let deleted = world.store().delete_message(id, world.alice.1);
    deleted.await.unwrap();
    nobody_is_asked_again(&world).await;
}

#[tokio::test]
async fn who_may_no_longer_read_the_channel_is_not_woken() {
    let world = world().await;
    sent_and_refused(&world, "Secret").await;
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    let store = world.store();
    let shut_out = store.set_member_overwrite(world.channel, world.bob.1, none, view);
    shut_out.await.unwrap();
    nobody_is_asked_again(&world).await;
}

#[tokio::test]
async fn who_has_hidden_the_author_meanwhile_is_not_woken() {
    let world = world().await;
    sent_and_refused(&world, "Secret").await;
    let blocked = world.store().block_user(world.bob.1, world.alice.1);
    blocked.await.unwrap();
    nobody_is_asked_again(&world).await;
}

#[tokio::test]
async fn who_has_read_it_meanwhile_is_not_woken() {
    let world = world().await;
    let id = sent_and_refused(&world, "Tea?").await;
    let seq = world.store().message(id).await.unwrap().unwrap().seq;
    let read = world.store().mark_read(world.bob.1, world.channel, seq.0);
    read.await.unwrap();
    nobody_is_asked_again(&world).await;
}

async fn only_mentions(world: &World) {
    let only = NotificationPreference::Mentions;
    let chosen = world.store().set_notification_preference(world.bob.1, only);
    chosen.await.unwrap();
}

/// Bob was there when it was written, and a second later he is not.
#[tokio::test]
async fn here_stays_whoever_was_connected_when_it_was_written() {
    let world = world().await;
    let store = world.store();
    let pingers = store.create_role("pingers", Permissions::MENTION_EVERYONE, false);
    let pingers = pingers.await.unwrap();
    store.assign_role(world.alice.1, pingers).await.unwrap();
    only_mentions(&world).await;
    let presence = world.state.hub.presence();
    presence.connect(world.bob.1);
    sent_and_refused(&world, "@here Tea?").await;
    presence.disconnect(world.bob.1);
    world.settles().await;
    assert_eq!(world.relay.all_messages()[0]["kind"], "mention");
}

#[tokio::test]
async fn only_the_devices_that_asked_for_it_get_the_repeat() {
    let world = world().await;
    let session = world.store().open_session(world.bob.1, "tablet").await;
    let app = slimm_server::http::router(world.state.clone());
    register_push(&app, &session.unwrap().access_token, "bobs-tablet").await;
    world.relay.answer_once("bobs-tablet", "retry");
    world.send("Tea?").await;
    world.settles().await;
    let to = |token: &str| world.tokens().iter().filter(|t| *t == token).count();
    assert_eq!((to("bobs-token"), to("bobs-tablet")), (1, 2));
}

/// The one that stood for both is gone, so the other still has to wake him.
#[tokio::test]
async fn a_message_covered_by_a_deleted_one_is_not_lost() {
    let world = world_with_bursts_of(10_000).await;
    let gone = sent_and_refused(&world, "Secret").await;
    world.send("Tea?").await;
    let deleted = world.store().delete_message(gone, world.alice.1);
    deleted.await.unwrap();
    world.has_postponed(1).await;
    assert_eq!(world.relay.attempt_count(), 1);
    world.make_due().await;
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

/// Neither the old text goes out nor is the push lost.
#[tokio::test]
async fn a_repeat_that_cannot_be_made_waits_for_a_later_try() {
    let world = world().await;
    sent_and_refused(&world, "Tea?").await;
    let away = "ALTER TABLE message_repost_authors RENAME TO away";
    world.sql(away).await;
    world.has_postponed(1).await;
    assert_eq!(world.relay.attempt_count(), 1);
    let back = "ALTER TABLE away RENAME TO message_repost_authors";
    world.sql(back).await;
    world.make_due().await;
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}
