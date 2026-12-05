// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a restart does for voice clips given up on. Only a clip that could not be read is tried
//! again, and only once its bytes read: main deploys continuously, so a clip the listener cannot
//! transcribe must not go back to it on every deploy.

use std::sync::atomic::Ordering;

use slimm_server::voice_transcripts::{Failure, MAX_ATTEMPTS, retry_clips_that_read_now};

use crate::attachments::text_search::{World, world};
use crate::attachments::voice_transcript_faults::{restarted_pass, transcribing_on};
use crate::attachments::voice_transcripts::{Fake, send_voice, transcript_of};

async fn restart(world: &World) -> usize {
    retry_clips_that_read_now(&world.store, &world.media)
        .await
        .unwrap()
}

/// Gives up on the clip of a new voice message whose file is gone; returns the message, the
/// attachment and the bytes it held.
async fn given_up_unreadable(world: &World, seed: u8) -> (String, String, Vec<u8>) {
    transcribing_on(world).await;
    let (message, attachment) = send_voice(world, seed).await;
    let bytes = world.media.read_attachment(&attachment).await.unwrap();
    world.media.delete_attachment(&attachment).await.unwrap();
    let engine = Fake::saying("never heard");
    for _ in 0..MAX_ATTEMPTS {
        restarted_pass(world, &engine).await;
    }
    assert_eq!(transcript_of(world, &message).await["status"], "failed");
    (message, attachment, bytes)
}

#[tokio::test]
async fn a_restart_leaves_a_clip_the_listener_kept_failing_to_its_daily_try() {
    let world = world().await;
    transcribing_on(&world).await;
    let (message, _) = send_voice(&world, 31).await;
    let broken = Fake::failing(Failure::Transient);
    for _ in 0..MAX_ATTEMPTS {
        restarted_pass(&world, &broken).await;
    }
    assert_eq!(transcript_of(&world, &message).await["status"], "failed");

    for _ in 0..3 {
        assert_eq!(restart(&world).await, 0, "a deploy is not a fix");
        restarted_pass(&world, &broken).await;
    }

    assert_eq!(broken.calls.load(Ordering::SeqCst), MAX_ATTEMPTS as usize);
    assert_eq!(transcript_of(&world, &message).await["status"], "failed");
}

#[tokio::test]
async fn a_clip_that_could_not_be_read_is_tried_again_once_a_restart_finds_it_readable() {
    let world = world().await;
    let (message, attachment, bytes) = given_up_unreadable(&world, 32).await;
    let fixed = Fake::saying("heard at last");
    assert_eq!(
        restart(&world).await,
        0,
        "still unreadable, so it keeps its wait"
    );
    restarted_pass(&world, &fixed).await;
    assert_eq!(fixed.calls.load(Ordering::SeqCst), 0);

    world
        .media
        .write_attachment(&attachment, bytes)
        .await
        .unwrap();
    assert_eq!(restart(&world).await, 1);
    restarted_pass(&world, &fixed).await;

    assert_eq!(transcript_of(&world, &message).await["status"], "ready");
}

#[tokio::test]
async fn a_readable_clip_the_listener_then_fails_is_not_retried_by_the_next_restart() {
    let world = world().await;
    let (message, attachment, bytes) = given_up_unreadable(&world, 33).await;
    world
        .media
        .write_attachment(&attachment, bytes)
        .await
        .unwrap();
    assert_eq!(restart(&world).await, 1);
    let broken = Fake::failing(Failure::Transient);
    restarted_pass(&world, &broken).await;
    assert_eq!(broken.calls.load(Ordering::SeqCst), 1);
    assert_eq!(transcript_of(&world, &message).await["status"], "failed");

    assert_eq!(
        restart(&world).await,
        0,
        "the listener's failure is not the read's"
    );
    restarted_pass(&world, &broken).await;
    assert_eq!(broken.calls.load(Ordering::SeqCst), 1);
}
