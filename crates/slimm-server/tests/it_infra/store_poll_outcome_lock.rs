// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A poll count republished after an account deletion takes its version under the
//! write lock, as a vote does, so a vote still in flight cannot lose to a stale frame. A vote
//! reads the clock there too, so one that waited out the poll's end is not counted.

use std::time::Duration;

use slimm_server::ids::{MessageId, UserId};
use slimm_server::store::{Ballot, NewPoll, PollEnd, Store, VoteError};

use crate::support;

/// A poll by `author` that has no end.
async fn asked(store: &Store, author: UserId) -> MessageId {
    let channel = store.create_channel("general", "text").await.unwrap();
    let message = MessageId::generate();
    let options = ["tabs".to_owned(), "spaces".to_owned()];
    store
        .send_poll_message(
            channel.id,
            author,
            message,
            "",
            NewPoll {
                question: "tabs or spaces?",
                options: &options,
                close_at: None,
                ranked: false,
                multiple: false,
                hides_previews: false,
                reply_to_id: None,
            },
            None,
        )
        .await
        .unwrap();
    message
}

#[tokio::test]
async fn poll_outcome_waits_for_a_write_in_flight() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-poll-outcome-lock").await;
    let user = store.create_user("nia", "Nia").await.unwrap();
    let message = asked(&store, user.id).await;

    let writer = pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let reader = store.clone();
    let outcome = tokio::spawn(async move { reader.poll_outcome(message).await });
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(
        !outcome.is_finished(),
        "the count was read while a write was in flight"
    );

    writer.commit().await.unwrap();
    let outcome = outcome.await.unwrap().unwrap().expect("the poll exists");
    assert_eq!(outcome.tally.len(), 2);
}

#[tokio::test]
async fn a_vote_that_waited_while_the_poll_ended_does_not_count() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-poll-end-lock").await;
    let user = store.create_user("nia", "Nia").await.unwrap();
    let message = asked(&store, user.id).await;

    let mut writer = pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let voter = store.clone();
    let vote =
        tokio::spawn(async move { voter.vote_poll(message, user.id, Ballot::Single(0)).await });
    tokio::time::sleep(Duration::from_millis(300)).await;
    sqlx::query("UPDATE polls SET close_at = CAST(unixepoch('subsec') * 1000 AS INTEGER)")
        .execute(&mut *writer)
        .await
        .unwrap();
    writer.commit().await.unwrap();

    let vote = vote.await.unwrap();
    assert!(matches!(vote, Err(VoteError::PollClosed)), "{vote:?}");
    assert!(matches!(
        store.end_poll(message).await.unwrap(),
        PollEnd::WasOver
    ));
}
