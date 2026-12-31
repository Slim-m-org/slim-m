// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Videos in the same check and pass as pictures, with a transcoder that works, refuses, or goes away
//! (decision 0180).

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::smaller::VideoTranscoder;

use super::smaller_files::{Rig, picture, plain, sealed};
use super::smaller_files_cut_off::{KEEP, PUT_BACK, daily_look, left_running, run};
use crate::support::video_transcoder::{Act, FakeTranscoder, smaller, transcoder_at, video};

const SIZE: usize = 300_000;

async fn put(rig: &Rig, number: u8) -> (String, Vec<u8>) {
    let bytes = video(number, SIZE);
    (rig.upload("clip.mp4", &bytes).await, bytes)
}

/// Starts what was checked, for these kinds of files.
async fn start(rig: &Rig, pictures: bool, videos: bool) -> (StatusCode, Value) {
    let turn = rig.state().await["turn"].clone();
    let body = json!({"turn": turn, "pictures": pictures, "videos": videos});
    rig.post("start", body).await
}

async fn make_videos_smaller(rig: &Rig) -> Value {
    rig.check("all").await;
    assert_eq!(start(rig, false, true).await.0, StatusCode::ACCEPTED);
    rig.until("done").await
}

#[tokio::test]
async fn without_a_transcoder_nothing_is_said_of_videos_and_they_stay() {
    let rig = Rig::new(plain).await;
    let (id, bytes) = put(&rig, 1).await;
    let said = rig.check("all").await;
    assert_eq!(said["has_video_transcoder"], false);
    assert_eq!(said["found"]["videos"]["files"], 1);
    assert_eq!(said["found"]["video_estimate"], Value::Null);
    assert_eq!(start(&rig, true, true).await.0, StatusCode::CONFLICT);
    assert_eq!(start(&rig, false, false).await.0, StatusCode::BAD_REQUEST);
    rig.start().await;
    assert_eq!(rig.until("done").await["looked"], 0);
    assert_eq!(rig.fetch(&id).await.2, bytes);
}

#[tokio::test]
async fn a_check_says_what_the_transcoder_measured_and_changes_nothing() {
    for media in [plain, sealed] {
        let fake = FakeTranscoder::start(&[]).await;
        let rig = Rig::beside(fake.transcoder(), media).await;
        for number in 0..3 {
            put(&rig, number).await;
        }
        let before = rig.files();
        let said = rig.check("all").await;
        let found = &said["found"]["video_estimate"];
        let saves = 3 * (SIZE - smaller(&video(0, SIZE)).len()) as i64;
        // Three that are off by 100 each, twice.
        assert_eq!(found["saves_from"], saves - 346);
        assert_eq!(found["saves_to"], saves + 346);
        assert_eq!(found["tried"], 3);
        assert_eq!(found["takes_seconds"], 3 * (2 + 5), "with its rests");
        assert_eq!(said["total"], 3);
        assert_eq!((rig.files(), rig.seen().await), (before, 0));
        assert!(fake.shrunk().is_empty());
    }
}

#[tokio::test]
async fn a_transcoder_that_goes_away_while_it_checks_leaves_no_number() {
    let fake = FakeTranscoder::start(&[Act::Smaller, Act::Leave]).await;
    let rig = Rig::beside(fake.transcoder(), plain).await;
    for number in 0..3 {
        put(&rig, number).await;
    }
    rig.upload("a.png", &picture(1)).await;
    let said = rig.check("all").await;
    assert_eq!(said["found"]["video_estimate"], Value::Null);
    assert_eq!(said["found"]["tried"], 1, "pictures are still told");
}

/// One bad file is no reason to say nothing of the others.
#[tokio::test]
async fn a_video_that_cannot_be_tried_counts_as_nothing_saved() {
    let each = (SIZE - smaller(&video(0, SIZE)).len()) as i64;
    for act in [Act::Vanish, Act::Rubbish] {
        let fake = FakeTranscoder::start(&[act, act]).await;
        let rig = Rig::beside(fake.transcoder(), plain).await;
        for number in 0..3 {
            put(&rig, number).await;
        }
        let found = rig.check("all").await["found"]["video_estimate"].clone();
        assert_eq!(found["tried"], 3, "{act:?}");
        let middle = found["saves_from"].as_i64().unwrap() + found["saves_to"].as_i64().unwrap();
        assert_eq!(middle / 2, 2 * each, "{act:?}");
    }
    let fake = FakeTranscoder::start(&[]).await;
    let rig = Rig::beside(fake.transcoder(), plain).await;
    let (missing, _) = put(&rig, 1).await;
    put(&rig, 2).await;
    std::fs::remove_file(rig.media.volume_dir().join(missing)).unwrap();
    let found = rig.check("all").await["found"]["video_estimate"].clone();
    assert_eq!(found["tried"], 2);
    assert!(found["saves_to"].as_i64().unwrap() >= each);
}

#[tokio::test]
async fn pictures_and_then_videos_are_made_smaller_and_still_open() {
    for media in [plain, sealed] {
        let fake = FakeTranscoder::start(&[]).await;
        let rig = Rig::beside(fake.transcoder(), media).await;
        let (one, sent) = put(&rig, 1).await;
        let (two, _) = put(&rig, 2).await;
        let photo = rig.upload("a.png", &picture(1)).await;
        rig.check("all").await;
        let (status, said) = start(&rig, true, true).await;
        assert_eq!(status, StatusCode::ACCEPTED);
        assert_eq!(
            (&said["total"], &said["pictures"]),
            (&json!(3), &json!(true))
        );
        let said = rig.until("done").await;
        assert_eq!((&said["made"], &said["looked"]), (&json!(3), &json!(3)));
        assert_eq!(said["videos"], true);

        let (name, kind, bytes) = rig.fetch(&one).await;
        assert!(name.contains("clip.mp4"), "{name}");
        assert_eq!((kind, bytes), ("video/mp4".to_owned(), smaller(&sent)));
        assert_eq!(rig.fetch(&photo).await.1, "image/jpeg");
        assert_eq!(rig.files().len(), 3, "what they replaced is gone");
        let mut wanted = vec![one, two];
        wanted.sort();
        assert_eq!(fake.shrunk(), wanted, "it got them plain and whole");
        // Nothing is left to do.
        assert_eq!(make_videos_smaller(&rig).await["total"], 0);
    }
}

#[tokio::test]
async fn an_app_that_knows_no_videos_starts_with_pictures_only() {
    let fake = FakeTranscoder::start(&[]).await;
    let rig = Rig::beside(fake.transcoder(), plain).await;
    let (id, sent) = put(&rig, 1).await;
    rig.upload("a.png", &picture(1)).await;
    let said = rig.make_smaller().await;
    assert_eq!((&said["made"], &said["videos"]), (&json!(1), &json!(false)));
    assert_eq!(rig.fetch(&id).await.2, sent);
}

#[tokio::test]
async fn what_the_transcoder_leaves_alone_stays_for_good_or_until_the_next_check() {
    let fake = FakeTranscoder::start(&[]).await;
    let rig = Rig::beside(fake.transcoder(), sealed).await;
    let (id, sent) = put(&rig, 1).await;
    for (act, is_for_good) in [
        (Act::Broken, false),
        (Act::NoRoom, false),
        (Act::Stays, true),
    ] {
        rig.check("all").await;
        fake.next(act);
        start(&rig, false, true).await;
        let said = rig.until("done").await;
        assert_eq!(
            (&said["made"], &said["looked"]),
            (&json!(0), &json!(1)),
            "{act:?}"
        );
        assert_eq!(rig.fetch(&id).await.2, sent);
        assert_eq!(rig.seen().await, i64::from(is_for_good), "{act:?}");
    }
    assert_eq!(
        rig.check("all").await["found"]["video_estimate"]["tried"],
        0
    );
}

/// Each of these is asked once more, and then left out so that the others get their turn.
#[tokio::test]
async fn a_video_that_breaks_the_transcoder_twice_is_passed_over() {
    for act in [
        Act::Vanish,
        Act::WrongDigest,
        Act::Rubbish,
        Act::HardlySmaller,
    ] {
        let fake = FakeTranscoder::start(&[]).await;
        let rig = Rig::beside(fake.transcoder(), plain).await;
        let mut both = [put(&rig, 1).await, put(&rig, 2).await];
        both.sort();
        rig.check("all").await;
        fake.next(act);
        fake.next(act);
        start(&rig, false, true).await;
        let said = rig.until("done").await;
        assert_eq!(
            (&said["made"], &said["looked"]),
            (&json!(1), &json!(2)),
            "{act:?}"
        );
        let [(bad, sent), (good, other)] = &both;
        assert_eq!(&rig.fetch(bad).await.2, sent, "{act:?}");
        assert_eq!(rig.fetch(good).await.2, smaller(other));
        assert_eq!(fake.shrunk(), [bad, bad, good].map(String::clone));
        assert_eq!(rig.files().len(), 2, "{:?}", rig.files());
    }
}

#[tokio::test]
async fn a_pause_ends_the_work_at_once_and_going_on_begins_the_video_anew() {
    let fake = FakeTranscoder::start(&[]).await;
    let rig = Rig::beside(fake.transcoder(), sealed).await;
    let (id, sent) = put(&rig, 1).await;
    rig.check("all").await;
    fake.next(Act::Slow);
    start(&rig, false, true).await;
    wait(|| fake.at_work() == 1).await;
    assert_eq!(rig.post("pause", json!({})).await.0, StatusCode::OK);
    wait(|| fake.at_work() == 0).await;
    assert_eq!(
        (rig.fetch(&id).await.2, rig.files().len()),
        (sent.clone(), 1)
    );
    rig.start().await;
    let said = rig.until("done").await;
    assert_eq!((&said["made"], &said["looked"]), (&json!(1), &json!(1)));
    assert_eq!(rig.fetch(&id).await.2, smaller(&sent));
}

async fn wait(until: impl Fn() -> bool) {
    for _ in 0..3000 {
        if until() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("it never came to that");
}

#[tokio::test]
async fn it_waits_for_a_transcoder_that_is_away_and_goes_on_once_it_is_back() {
    let fake = FakeTranscoder::start(&[]).await;
    let addr = fake.addr;
    let rig = Rig::beside(transcoder_at(addr), plain).await;
    let (id, sent) = put(&rig, 1).await;
    rig.check("all").await;
    drop(fake);
    tokio::time::sleep(Duration::from_millis(100)).await;
    start(&rig, false, true).await;
    for _ in 0..500 {
        if rig.state().await["waiting_for"] == "transcoder" {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let said = rig.state().await;
    assert_eq!(
        (&said["state"], &said["waiting_for"]),
        (&json!("running"), &json!("transcoder"))
    );
    assert_eq!(rig.fetch(&id).await.2, sent);
    let _back = FakeTranscoder::start_at(addr, &[]).await;
    assert_eq!(rig.until("done").await["made"], 1);
}

#[tokio::test]
async fn a_transcoder_with_another_secret_counts_as_away() {
    let fake = FakeTranscoder::start(&[]).await;
    let other = format!("http://{}", fake.addr);
    let other = VideoTranscoder::new(Some((other, "another secret of 32 characters!".to_owned())));
    let rig = Rig::beside(other, plain).await;
    let (id, sent) = put(&rig, 1).await;
    assert_eq!(
        rig.check("all").await["found"]["video_estimate"],
        Value::Null
    );
    assert_eq!(rig.fetch(&id).await.2, sent);
}

/// A database from before the pass, put back over the files from after it: what the transcoder made is
/// known by its end, and one that is cut short is not taken for it.
#[tokio::test]
async fn an_older_database_finds_the_smaller_video_and_no_cut_one() {
    for media in [plain, sealed] {
        let fake = FakeTranscoder::start(&[]).await;
        let rig = Rig::beside(fake.transcoder(), media).await;
        let (id, sent) = put(&rig, 1).await;
        run(&rig, &KEEP).await;
        make_videos_smaller(&rig).await;
        let files = rig.files();
        run(&rig, &PUT_BACK).await;
        let (_, kind, bytes) = rig.fetch(&id).await;
        assert_eq!((kind, bytes), ("video/mp4".to_owned(), smaller(&sent)));
        daily_look(&rig).await;
        assert_eq!(rig.files(), files, "the only copy stays");
        assert_eq!(files.len(), 1);
    }
    let rig = Rig::new(plain).await;
    let (id, sent) = put(&rig, 1).await;
    let at = rig.media.volume_dir();
    let whole = smaller(&sent);
    std::fs::write(at.join(format!("{id}.small")), &whole[..whole.len() - 1]).unwrap();
    std::fs::remove_file(at.join(&id)).unwrap();
    assert_ne!(rig.try_fetch(&id).await, StatusCode::OK);
}

/// A stop between the smaller file and its row, and one between its row and the end of the original.
#[tokio::test]
async fn a_stop_in_the_middle_leaves_a_video_that_opens_and_the_next_start_goes_on() {
    for media in [plain, sealed] {
        let fake = FakeTranscoder::start(&[]).await;
        let rig = Rig::beside(fake.transcoder(), media).await;
        let (id, sent) = put(&rig, 1).await;
        rig.check("all").await;
        let at = rig.media.volume_dir();
        std::fs::write(at.join(format!("{id}.small")), b"half a vid").unwrap();
        assert_eq!(rig.fetch(&id).await.2, sent);
        sqlx::query("UPDATE make_smaller SET kinds = 2, step = 2")
            .execute(&rig.pool)
            .await
            .unwrap();
        left_running(&rig, "").await;
        assert_eq!(rig.until("done").await["made"], 1);
        let files = rig.files();
        assert_eq!(rig.fetch(&id).await.2, smaller(&sent));

        std::fs::write(at.join(&id), &sent).unwrap();
        assert_eq!(rig.fetch(&id).await.2, smaller(&sent));
        left_running(&rig, &id).await;
        rig.until("done").await;
        assert_eq!(rig.files(), files);
        assert_eq!(files.len(), 1);
        assert_eq!(fake.shrunk().len(), 1, "it is made once");
    }
}

/// Whoever was at a video when somebody checked again is out, and changes nothing.
#[tokio::test]
async fn a_new_check_takes_the_video_from_the_pass_before() {
    let fake = FakeTranscoder::start(&[]).await;
    let rig = Rig::beside(fake.transcoder(), plain).await;
    let (id, sent) = put(&rig, 1).await;
    rig.check("all").await;
    fake.next(Act::Slow);
    start(&rig, false, true).await;
    wait(|| fake.at_work() == 1).await;
    rig.post("pause", json!({})).await;
    rig.check("all").await;
    wait(|| fake.at_work() == 0).await;
    assert_eq!((rig.fetch(&id).await.2, rig.files().len()), (sent, 1));
    start(&rig, false, true).await;
    assert_eq!(rig.until("done").await["made"], 1);
    assert_eq!(fake.shrunk().len(), 2);
}
