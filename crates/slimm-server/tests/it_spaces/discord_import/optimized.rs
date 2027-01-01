// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy that stores its pictures smaller, alone and beside copies that do not (decision 0180).

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::{Spec, cdn};
use slimm_server::discord::import::Options;
use slimm_server::media::to_hex;
use uuid::Uuid;

use super::world::{Side, about};
use crate::support::video_transcoder::{FakeTranscoder, smaller};

const PHOTOS: u64 = 5;

const MADE: &str = "SELECT COUNT(*) FROM attachments WHERE full_size > 0";

/// Pictures of messages that a later pass would look at.
const UNSEEN: &str = "SELECT COUNT(*) FROM attachments a
     WHERE content_type LIKE 'image/%' AND looked_at = 0
       AND EXISTS (SELECT 1 FROM message_attachments m WHERE m.sha256 = a.sha256)";

fn options(optimize_files: bool) -> Options {
    Options {
        optimize_files,
        avatars: false,
        ..Options::default()
    }
}

async fn side(prefix: &str) -> Side {
    let spec = Spec {
        messages: 600,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.fake.faults().change(|plan| plan.photos = PHOTOS);
    side
}

/// How photo `number` is stored: its type, its size and what was sent.
async fn stored(side: &Side, number: u64) -> Option<(String, i64, i64)> {
    let sha256 = Sha256::digest(cdn::photo(number)).to_vec();
    let sql = "SELECT content_type, size, full_size FROM attachments WHERE sha256 = ?";
    let row: Option<(String, i64, i64)> = sqlx::query_as(sql)
        .bind(&sha256)
        .fetch_optional(&side.pool)
        .await
        .unwrap();
    if let Some((_, size, _)) = &row {
        let opened = side.state.media.open_attachment(&to_hex(&sha256)).await;
        assert_eq!(
            opened.unwrap().1,
            *size as u64,
            "the row and its file agree"
        );
    }
    row
}

fn assert_small(row: Option<(String, i64, i64)>, number: u64) {
    let (kind, size, full) = row.expect("it is here");
    let sent = cdn::photo(number).len() as i64;
    assert_eq!((kind.as_str(), full), ("image/jpeg", sent));
    assert!(size * 10 <= sent * 9, "{size} of {sent}");
}

fn assert_as_sent(row: Option<(String, i64, i64)>, number: u64) {
    let sent = cdn::photo(number).len() as i64;
    assert_eq!(row, Some(("image/png".to_owned(), sent, 0)));
}

#[tokio::test(flavor = "multi_thread")]
async fn pictures_are_stored_smaller_once_and_the_report_says_how_much_that_saved() {
    let side = side("import-smaller").await;
    let differences = side.copy(options(true)).await;
    assert!(about(&differences, "file_missing").is_empty());
    assert!(
        !differences
            .iter()
            .any(|it| it.kind.starts_with("pictures_smaller"))
    );
    side.assert_same().await;
    for number in 0..PHOTOS {
        assert_small(stored(&side, number).await, number);
    }
    let report = side.status().await.report.unwrap();
    assert!(report.smaller_pictures >= PHOTOS as i64);
    assert_eq!(report.smaller_pictures, side.count(MADE).await);
    let saved = "SELECT SUM(full_size - size) FROM attachments WHERE full_size > 0";
    assert_eq!(report.smaller_saved_bytes, side.count(saved).await);
    let undigested =
        "SELECT COUNT(*) FROM attachments WHERE (full_size > 0) = (small_sha256 IS NULL)";
    assert_eq!(side.count(undigested).await, 0);
    let others =
        "SELECT COUNT(*) FROM attachments WHERE content_type NOT LIKE 'image/%' AND full_size > 0";
    assert_eq!(side.count(others).await, 0);
    assert_eq!(
        side.count(UNSEEN).await,
        0,
        "a later pass has nothing to do"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_who_does_not_ask_gets_smaller_pictures() {
    assert!(!Options::default().optimize_files);
    let side = side("import-as-sent").await;
    side.copy(options(false)).await;
    for number in 0..PHOTOS {
        assert_as_sent(stored(&side, number).await, number);
    }
    let report = side.status().await.report.unwrap();
    assert_eq!(
        (report.smaller_pictures, report.smaller_saved_bytes),
        (0, 0)
    );
}

const NEW: u64 = 1_798_048_209_000_000 / 1000 * 1000;

/// A picture as Discord's answer names it, whose bytes are photo `number` of a thousand.
fn attachment(side: &Side, number: u64) -> Value {
    named(side, NEW + number, "new.png", cdn::photo(number).len())
}

fn named(side: &Side, id: u64, name: &str, size: usize) -> Value {
    let path = format!("attachments/7/{id}/{name}");
    json!({
        "id": id.to_string(), "filename": name, "size": size,
        "url": cdn::signed(&side.base, &path), "proxy_url": cdn::signed(&side.base, &path),
        "width": 160, "height": 120,
    })
}

/// Gives a message without files these.
async fn attach(side: &Side, sent: &[Value]) -> Uuid {
    let general = side.fake.world().channels[6].id;
    let plain: Uuid = sqlx::query_scalar(
        "SELECT m.id FROM messages m WHERE m.channel_id = ? AND m.deleted_at IS NULL
            AND NOT EXISTS (SELECT 1 FROM message_attachments a WHERE a.message_id = m.id)
          ORDER BY m.seq LIMIT 1",
    )
    .bind(side.id(Kind::Channel, general).await)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    side.fake.rewrite(
        Snowflake::from_uuid(plain).unwrap().0,
        json!({ "content": "new files", "attachments": sent }),
    );
    plain
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_copy_with_the_other_choice_changes_only_what_is_new() {
    for optimized_first in [false, true] {
        let side = side("import-other-choice").await;
        side.copy(options(optimized_first)).await;
        let before = stored(&side, 0).await;
        side.fake.faults().change(|plan| plan.photos = 1000);
        let sent = [attachment(&side, 0), attachment(&side, 500)];
        let plain = attach(&side, &sent).await;
        side.copy(options(!optimized_first)).await;
        assert_eq!(
            stored(&side, 0).await,
            before,
            "the same bytes stay as they were"
        );
        let new = stored(&side, 500).await;
        if optimized_first {
            assert_small(before, 0);
            assert_as_sent(new, 500);
        } else {
            assert_as_sent(before, 0);
            assert_small(new, 500);
        }
        let held = "SELECT COUNT(*) FROM message_attachments WHERE message_id = ?";
        let held: i64 = sqlx::query_scalar(held)
            .bind(plain)
            .fetch_one(&side.pool)
            .await
            .unwrap();
        assert_eq!(held, 2);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn what_somebody_uploaded_here_before_stays_as_they_sent_it() {
    let side = side("import-own-upload").await;
    let photo = cdn::photo(0);
    let sha256 = Sha256::digest(&photo).to_vec();
    let media = &side.state.media;
    media
        .write_attachment(&to_hex(&sha256), photo.clone())
        .await
        .unwrap();
    let (store, size) = (&side.state.store, photo.len() as i64);
    store
        .store_attachment(&sha256, size, "image/png", "mine.png", Some(side.admin))
        .await
        .unwrap();
    side.copy(options(true)).await;
    assert_as_sent(stored(&side, 0).await, 0);
    assert_small(stored(&side, 1).await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_restart_in_the_middle_leaves_no_picture_out() {
    let mut side = side("import-smaller-cut").await;
    side.fake.faults().change(|plan| plan.photos = 40);
    side.begin_agreed().await;
    side.start(options(true)).await;
    while side.count(MADE).await == 0 {
        tokio::time::sleep(std::time::Duration::from_millis(5)).await;
    }
    side.restarted().await;
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    side.assert_same().await;
    assert_eq!(side.count(UNSEEN).await, 0);
    let small = side.count(MADE).await;
    assert_eq!(side.status().await.report.unwrap().smaller_pictures, small);
}

/// Copies a server as optimized that has a new video. What is stored of it once nothing works any
/// more, and what was sent.
async fn copy_with_a_video(transcoder: Option<&FakeTranscoder>) -> (Side, Vec<u8>, Vec<u8>) {
    let mut side = side("import-video").await;
    if let Some(transcoder) = transcoder {
        side.state.video_transcoder = transcoder.transcoder();
    }
    side.copy(options(false)).await;
    let sent = cdn::file_bytes(NEW, "clip.mp4");
    attach(&side, &[named(&side, NEW, "clip.mp4", sent.len())]).await;
    side.copy(options(true)).await;
    let id = to_hex(&Sha256::digest(&sent));
    for _ in 0..300 {
        let made = "SELECT COUNT(*) FROM make_smaller WHERE state = 'done'";
        if transcoder.is_none() || side.count(made).await == 1 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    let stored = side.state.media.read_attachment(&id).await.unwrap();
    (side, stored, sent)
}

#[tokio::test(flavor = "multi_thread")]
async fn an_optimized_copy_has_its_videos_made_smaller_afterwards_where_a_transcoder_is() {
    let transcoder = FakeTranscoder::start(&[]).await;
    let (side, stored, sent) = copy_with_a_video(Some(&transcoder)).await;
    assert_eq!(stored, smaller(&sent));
    assert_eq!(transcoder.shrunk().len(), 1);
    let only_these = "SELECT COUNT(*) FROM make_smaller WHERE only_new AND kinds = 2 AND total = 1";
    assert_eq!(side.count(only_these).await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn without_a_transcoder_an_optimized_copy_leaves_its_videos_for_later() {
    let (side, stored, sent) = copy_with_a_video(None).await;
    assert_eq!(stored, sent);
    assert_eq!(
        side.count("SELECT COUNT(*) FROM make_smaller").await,
        0,
        "nobody was told of a pass"
    );
    let marked =
        "SELECT COUNT(*) FROM attachments WHERE content_type LIKE 'video/%' AND looked_at > 0";
    assert_eq!(
        side.count(marked).await,
        0,
        "a transcoder that comes later does not begin by itself"
    );
}
