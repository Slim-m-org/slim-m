// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the push outbox does when something fails on its way: the relay, the database, the server.

use std::time::Duration;

use slimm_server::notifications::NotificationPreference;
use slimm_server::permissions::Permissions;
use slimm_server::push::{PushSender, outbox};
use slimm_server::store::{PUSH_LIFE_MS, Resumed, Wake};

use crate::push_endpoints::harness::{WAIT_TIMEOUT, register_push, wait_until};
use crate::push_endpoints::outbox::{World, now_ms, world, world_with_bursts_of};

fn by_alice(world: &World) -> Wake {
    Wake::by(world.alice.1)
}

/// The loop the server starts, not one look by hand.
#[tokio::test]
async fn a_started_server_sends_what_was_left() {
    let world = world().await;
    world.left("Tea?", by_alice(&world)).await;
    tokio::time::sleep(Duration::from_millis(5)).await;
    outbox::spawn_waiting_pushes(world.state.clone());
    let first_look = Duration::from_secs(5) + WAIT_TIMEOUT;
    assert!(wait_until(|| world.relay.call_count() == 1, first_look).await);
    world.settles().await;

    // The same loop learns of a push that failed meanwhile; here its next try is due at once.
    world
        .sql(
            "CREATE TRIGGER soon AFTER UPDATE OF next_try_at ON push_outbox
             WHEN NEW.next_try_at > 0 BEGIN
                 UPDATE push_outbox SET next_try_at = 0 WHERE message_id = NEW.message_id;
             END",
        )
        .await;
    world.relay.refuse_next_call(404, None);
    world.send("Milk?").await;
    assert!(wait_until(|| world.relay.call_count() == 2, WAIT_TIMEOUT).await);
}

#[tokio::test]
async fn a_server_with_push_switched_off_empties_the_table() {
    let world = world().await;
    world.left("Tea?", by_alice(&world)).await;
    let mut state = world.state.clone();
    state.push = PushSender::disabled();
    outbox::spawn_waiting_pushes(state);
    world.settles().await;
}

#[tokio::test]
async fn a_refusal_of_the_whole_request_is_tried_again_later_and_not_at_once() {
    let world = world().await;
    world.relay.refuse_next_call(404, None);
    world.send("Tea?").await;
    world.has_postponed(1).await;
    assert_eq!(world.relay.attempt_count(), 1);
    world.make_due().await;
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

#[tokio::test]
async fn a_look_ends_at_a_relay_that_does_not_answer() {
    let world = world().await;
    for content in ["Tea?", "Milk?", "Sugar?"] {
        world.left(content, by_alice(&world)).await;
    }
    world.relay.refuse_next_call(404, None);
    let started_at = now_ms() + 1;
    let went_on = outbox::pass(&world.state, started_at).await.unwrap();
    assert!(!went_on);
    assert_eq!(world.relay.attempt_count(), 1);
    world.has_postponed(1).await;
    world.make_due().await;
    assert!(outbox::pass(&world.state, started_at).await.unwrap());
    world.settles().await;
}

/// It may have grown too old while the ones before it were tried.
#[tokio::test]
async fn the_age_is_looked_at_right_before_the_try() {
    let world = world().await;
    let id = world.left("Tea?", by_alice(&world)).await;
    let aged = sqlx::query("UPDATE push_outbox SET made_at = made_at - ?").bind(PUSH_LIFE_MS);
    aged.execute(&world.pool).await.unwrap();
    let resumed = world.store().resume_push(id, &|_| 0).await.unwrap();
    assert!(matches!(resumed, Resumed::GivenUp), "{resumed:?}");
    assert_eq!(world.waiting().await, 0);
}

/// Each try is counted before it begins, so one that ends the server cannot come back for ever.
#[tokio::test]
async fn a_message_that_ends_every_server_is_given_up() {
    let world = world().await;
    let id = world.left("Tea?", by_alice(&world)).await;
    for _ in 0..3 {
        let due = world.store().due_pushes(now_ms(), now_ms() + 1);
        let is_first = due.await.unwrap() == [id];
        let resumed = world.store().resume_push(id, &|_| 0).await.unwrap();
        assert!(matches!(resumed, Resumed::Try(_)), "{resumed:?}");
        let at_once = world.store().due_pushes(now_ms(), now_ms() + 1);
        assert!(at_once.await.unwrap().is_empty(), "first: {is_first}");
    }
    let resumed = world.store().resume_push(id, &|_| 0).await.unwrap();
    assert!(matches!(resumed, Resumed::GivenUp), "{resumed:?}");
    assert_eq!(world.waiting().await, 0);
}

#[tokio::test]
async fn an_answered_push_whose_row_cannot_be_removed_is_not_sent_again() {
    let world = world().await;
    world
        .sql(
            "CREATE TRIGGER full BEFORE DELETE ON push_outbox
             BEGIN SELECT RAISE(ABORT, 'the disk is full'); END",
        )
        .await;
    world.send("Tea?").await;
    assert!(wait_until(|| world.relay.call_count() == 1, WAIT_TIMEOUT).await);
    tokio::time::sleep(Duration::from_millis(300)).await;
    world.wake_up().await;
    assert_eq!((world.waiting().await, world.relay.call_count()), (1, 1));
    world.sql("DROP TRIGGER full").await;
    world.settles().await;
}

#[tokio::test]
async fn two_looks_at_once_send_it_once() {
    let world = world().await;
    world.left("Tea?", by_alice(&world)).await;
    let later = now_ms() + 1;
    let (one, two) = tokio::join!(
        outbox::pass(&world.state, later),
        outbox::pass(&world.state, later),
    );
    assert!(one.is_ok() && two.is_ok());
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

/// The second message counts on the push of the first, which then does not get through.
#[tokio::test]
async fn a_burst_is_not_settled_by_a_push_that_failed() {
    let world = world_with_bursts_of(10_000).await;
    world.relay.fail_next_calls(3);
    let first = world.send("Tea?").await;
    world.send("Or milk?").await;
    world.has_postponed(2).await;
    assert!(world.relay.call_count() == 0 && world.relay.attempt_count() == 3);

    let gone = world.store().delete_message(first, world.alice.1);
    gone.await.unwrap();
    world.make_due().await;
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.tokens(), ["bobs-token"]);
}

/// `@here` means who was there, not who is back after the restart.
#[tokio::test]
async fn here_is_whoever_was_connected_when_it_was_written() {
    let world = world().await;
    let (alice, bob) = (world.alice.1, world.bob.1);
    let pingers = world
        .store()
        .create_role("pingers", Permissions::MENTION_EVERYONE, false);
    let pingers = pingers.await.unwrap();
    world.store().assign_role(alice, pingers).await.unwrap();
    let only_mentions = NotificationPreference::Mentions;
    let chosen = world
        .store()
        .set_notification_preference(bob, only_mentions);
    chosen.await.unwrap();

    // Connected by now, but not when it was written.
    world.left("@here Tea?", by_alice(&world)).await;
    world.state.hub.presence().connect(bob);
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.tokens().len(), 0);

    world.left("@here Tea?", by_alice(&world)).await;
    world.state.hub.presence().disconnect(bob);
    world.wake_up().await;
    world.settles().await;
    assert_eq!(world.relay.all_messages()[0]["kind"], "mention");
}

/// The phone has it, so only the tablet is still owed one, for the whole burst.
#[tokio::test]
async fn a_burst_that_reached_one_of_two_devices_waits_for_the_other() {
    let world = world_with_bursts_of(10_000).await;
    let session = world.store().open_session(world.bob.1, "tablet").await;
    let app = slimm_server::http::router(world.state.clone());
    register_push(&app, &session.unwrap().access_token, "bobs-tablet").await;
    world.relay.set_status("bobs-tablet", "retry");
    world.send("Tea?").await;
    world.send("Or milk?").await;
    world.has_postponed(2).await;
    let one_each = "SELECT COUNT(*) FROM push_outbox WHERE LENGTH(waiting) = 16";
    let one_each = sqlx::query_scalar::<_, i64>(one_each);
    assert_eq!(one_each.fetch_one(&world.pool).await.unwrap(), 2);

    let to = |token: &str| world.tokens().iter().filter(|t| *t == token).count();
    let (phone, tablet) = (to("bobs-token"), to("bobs-tablet"));
    world.relay.set_status("bobs-tablet", "delivered");
    world.make_due().await;
    world.wake_up().await;
    world.settles().await;
    assert_eq!((phone, to("bobs-token")), (1, 1));
    assert_eq!(to("bobs-tablet"), tablet + 1);
}

/// Who was not asked yet is written down first, and the next try, perhaps of the next server, keeps
/// to that.
#[tokio::test]
async fn the_devices_are_asked_in_the_order_they_were_written_down_in() {
    let world = world().await;
    let mut tokens = Vec::new();
    let app = slimm_server::http::router(world.state.clone());
    for name in ["tablet", "laptop"] {
        let session = world.store().open_session(world.bob.1, name).await.unwrap();
        register_push(&app, &session.access_token, name).await;
    }
    let devices =
        "SELECT id, push_token_ref FROM devices WHERE push_token_ref IS NOT NULL ORDER BY id";
    let mut devices: Vec<(Vec<u8>, String)> = sqlx::query_as(devices)
        .fetch_all(&world.pool)
        .await
        .unwrap();
    assert_eq!(devices.len(), 3);
    for _ in 0..2 {
        devices.reverse();
        let (ids, names): (Vec<_>, Vec<_>) = devices.iter().cloned().unzip();
        world.left("Tea?", by_alice(&world)).await;
        let written = sqlx::query("UPDATE push_outbox SET waiting = ?, next_try_at = 0");
        written
            .bind(ids.concat())
            .execute(&world.pool)
            .await
            .unwrap();
        tokens.extend(names);
        let next = world.next_server();
        outbox::pass(&next, now_ms() + 1).await.unwrap();
        world.settles().await;
        assert_eq!(world.tokens(), tokens);
    }
}

/// They fail a moment apart, and a delay of its own for each would make several pushes of them.
#[tokio::test]
async fn what_failed_together_is_tried_together() {
    let world = world().await;
    world.relay.fail_next_calls(100);
    for content in ["Tea?", "Milk?", "Sugar?"] {
        world.send(content).await;
    }
    world.has_postponed(3).await;
    let apart = "SELECT MAX(next_try_at) - MIN(next_try_at) FROM push_outbox";
    let apart = sqlx::query_scalar::<_, i64>(apart);
    assert!(apart.fetch_one(&world.pool).await.unwrap() < 1_000);
}
