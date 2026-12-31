// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server that stops anywhere while it makes a file smaller goes on where it was, and the file
//! opens before and after (decision 0180, the four steps).

use std::time::{Duration, SystemTime};

use serde_json::json;
use slimm_server::blobs::collect_garbage;
use slimm_server::media::Media;
use slimm_server::store::Store;

use super::smaller_files::{Rig, picture, plain, sealed};

/// As a restart finds it: the pass was at `position` and still runs.
pub async fn left_running(rig: &Rig, position: &str) {
    sqlx::query("UPDATE make_smaller SET state = 'running', position = ? WHERE id = 1")
        .bind(slimm_server::media::from_hex(position).unwrap_or_default())
        .execute(&rig.pool)
        .await
        .unwrap();
    let state = crate::support::app::builder(rig.store.clone())
        .media(rig.media.clone())
        .video_transcoder(rig.transcoder.clone());
    slimm_server::smaller::spawn_smaller_files(state.build());
}

#[tokio::test]
async fn stopped_before_the_row_changed_it_makes_the_file_again() {
    for media in [plain, sealed] as [fn(&Store) -> Media; 2] {
        let rig = Rig::new(media).await;
        let photo = picture(1);
        let id = rig.upload("a.png", &photo).await;
        rig.check("all").await;
        // What an earlier try left behind is not what this one makes.
        let leftover = rig.media.volume_dir().join(format!("{id}.small"));
        std::fs::write(&leftover, b"half a pict").unwrap();
        assert_eq!(
            rig.fetch(&id).await.2,
            photo,
            "the row still names the whole one"
        );
        left_running(&rig, "").await;
        assert_eq!(rig.until("done").await["made"], 1);
        let (_, kind, bytes) = rig.fetch(&id).await;
        assert_eq!(kind, "image/jpeg");
        assert_eq!(image::load_from_memory(&bytes).unwrap().width(), 201);
        assert_eq!(rig.files().len(), 1, "{:?}", rig.files());
    }
}

#[tokio::test]
async fn stopped_before_the_replaced_file_was_gone_it_removes_it() {
    for media in [plain, sealed] as [fn(&Store) -> Media; 2] {
        let rig = Rig::new(media).await;
        let photo = picture(1);
        let id = rig.upload("a.png", &photo).await;
        rig.make_smaller().await;
        let small = rig.fetch(&id).await.2;
        let replaced = rig.media.volume_dir().join(&id);
        std::fs::write(&replaced, &photo).unwrap();
        assert_eq!(
            rig.fetch(&id).await.2,
            small,
            "the row names the smaller one"
        );
        left_running(&rig, &id).await;
        rig.until("done").await;
        assert_eq!(rig.files().len(), 1, "{:?}", rig.files());
        assert_eq!(rig.fetch(&id).await.2, small);
    }
}

#[tokio::test]
async fn a_check_that_a_restart_cut_short_begins_again() {
    let rig = Rig::new(plain).await;
    rig.upload("a.png", &picture(1)).await;
    rig.check("all").await;
    sqlx::query("UPDATE make_smaller SET state = 'checking', found = NULL")
        .execute(&rig.pool)
        .await
        .unwrap();
    let state = crate::support::app::builder(rig.store.clone()).media(rig.media.clone());
    slimm_server::smaller::spawn_smaller_files(state.build());
    assert_eq!(rig.until("checked").await["found"]["tried"], 1);
}

#[tokio::test]
async fn deleting_a_file_that_was_made_smaller_leaves_nothing() {
    for media in [plain, sealed] as [fn(&Store) -> Media; 2] {
        let rig = Rig::new(media).await;
        rig.upload("a.png", &picture(1)).await;
        rig.make_smaller().await;
        sqlx::query("UPDATE attachments SET created_at = 1")
            .execute(&rig.pool)
            .await
            .unwrap();
        for freed in rig.store.sweep_orphaned_attachments().await.unwrap() {
            rig.media.delete_attachment(&freed).await.unwrap();
        }
        assert!(rig.files().is_empty(), "{:?}", rig.files());
    }
}

/// Copies in every form that a stop can leave, beside one file as sent and one made smaller.
#[tokio::test]
async fn the_daily_look_removes_only_the_forms_that_no_row_names() {
    let rig = Rig::new(plain).await;
    let small = rig.upload("a.png", &picture(1)).await;
    rig.make_smaller().await;
    let whole = rig.upload("b.png", &picture(2)).await;
    let mut wanted = [format!("{small}.small"), whole.clone()];
    wanted.sort();
    assert_eq!(rig.files(), wanted);
    let left = [
        small.clone(),
        format!("{small}.orig"),
        format!("{whole}.small"),
        format!("{whole}.orig"),
    ];
    for name in &left {
        std::fs::write(rig.media.volume_dir().join(name), b"left over").unwrap();
    }
    let in_an_hour = SystemTime::now() + Duration::from_secs(60 * 60);
    collect_garbage(&rig.store, &rig.media, in_an_hour)
        .await
        .unwrap();
    assert_eq!(
        rig.files().len(),
        6,
        "some of them may be about to get a row"
    );
    let in_two_days = SystemTime::now() + Duration::from_secs(48 * 60 * 60);
    collect_garbage(&rig.store, &rig.media, in_two_days)
        .await
        .unwrap();
    assert_eq!(rig.files(), wanted);
}

pub const KEEP: [&str; 2] = [
    "CREATE TABLE kept_rows AS SELECT * FROM attachments",
    "CREATE TABLE kept_ledger AS SELECT * FROM sealed_blobs",
];
pub const PUT_BACK: [&str; 3] = [
    "UPDATE attachments SET size = k.size, content_type = k.content_type, full_size = k.full_size,
            small_sha256 = k.small_sha256, looked_at = k.looked_at
       FROM kept_rows k WHERE k.sha256 = attachments.sha256",
    "DELETE FROM sealed_blobs",
    "INSERT INTO sealed_blobs SELECT * FROM kept_ledger",
];

pub async fn run(rig: &Rig, statements: &[&'static str]) {
    for sql in statements {
        sqlx::query(*sql).execute(&rig.pool).await.unwrap();
    }
}

pub async fn daily_look(rig: &Rig) {
    let in_two_days = SystemTime::now() + Duration::from_secs(48 * 60 * 60);
    collect_garbage(&rig.store, &rig.media, in_two_days)
        .await
        .unwrap();
}

/// What the ledger says of the one attachment, by suffix.
async fn recorded(rig: &Rig) -> Vec<String> {
    sqlx::query_scalar("SELECT suffix FROM sealed_blobs")
        .fetch_all(&rig.pool)
        .await
        .unwrap()
}

/// A backup of the database from before a pass, put back over the files from after it.
#[tokio::test]
async fn an_older_database_finds_the_smaller_file_and_keeps_it() {
    for (media, is_sealed) in [(plain as fn(&Store) -> Media, false), (sealed, true)] {
        for looks_first in [true, false] {
            let rig = Rig::new(media).await;
            let id = rig.upload("a.png", &picture(1)).await;
            run(&rig, &KEEP).await;
            rig.make_smaller().await;
            let (small, files) = (rig.fetch(&id).await.2, rig.files());
            run(&rig, &PUT_BACK).await;
            if looks_first {
                daily_look(&rig).await;
            }
            assert_eq!(rig.files(), files, "the only copy stays");
            let (_, kind, bytes) = rig.fetch(&id).await;
            assert_eq!((kind.as_str(), bytes), ("image/jpeg", small));
            let expected: &[&str] = if is_sealed { &[".small"] } else { &[] };
            assert_eq!(recorded(&rig).await, expected);
            daily_look(&rig).await;
            assert_eq!(rig.files(), files);
        }
    }
}

/// The files of a backup from before a pass, put back under the database from after it.
#[tokio::test]
async fn a_newer_database_finds_the_file_as_it_was_sent_and_keeps_it() {
    for (media, is_sealed) in [(plain as fn(&Store) -> Media, false), (sealed, true)] {
        for looks_first in [true, false] {
            let rig = Rig::new(media).await;
            let photo = picture(1);
            let id = rig.upload("a.png", &photo).await;
            let files = rig.files();
            let at = rig.media.volume_dir().join(&files[0]);
            let before = std::fs::read(&at).unwrap();
            rig.make_smaller().await;
            std::fs::remove_file(rig.media.volume_dir().join(&rig.files()[0])).unwrap();
            std::fs::write(&at, before).unwrap();
            if looks_first {
                daily_look(&rig).await;
            }
            assert_eq!(rig.files(), files, "the only copy stays");
            let (_, kind, bytes) = rig.fetch(&id).await;
            assert_eq!(kind, "image/png");
            assert!(bytes == photo);
            let expected: &[&str] = if is_sealed { &[""] } else { &[] };
            assert_eq!(recorded(&rig).await, expected);
            assert_eq!(rig.make_smaller().await["made"], 1, "it is looked at again");
        }
    }
}

#[tokio::test]
async fn a_pass_leaves_a_kept_original_where_the_copy_beside_it_is_damaged() {
    let rig = Rig::new(plain).await;
    let on = json!({"enabled": true, "keep_original": true});
    rig.ask(&rig.admin, "PATCH", "/space/media-compression", on)
        .await;
    let photo = super::compression::phone_photo();
    let id = rig.upload("a.jpg", &photo).await;
    let before = rig.files();
    assert_eq!(before.len(), 2);
    let copy = rig.media.volume_dir().join(&id);
    let whole = std::fs::read(&copy).unwrap();
    std::fs::write(&copy, &whole[..whole.len() / 2]).unwrap();
    let said = rig.make_smaller().await;
    assert_eq!((&said["made"], &said["looked"]), (&json!(0), &json!(1)));
    assert_eq!(rig.files(), before);
    // A pass that finds the copy whole takes the original away after all.
    std::fs::write(&copy, &whole).unwrap();
    assert_eq!(rig.make_smaller().await["made"], 1);
    assert_eq!(rig.files(), std::slice::from_ref(&id));
}

/// A picture that ends the server would else end it again after every start.
#[tokio::test]
async fn a_picture_the_server_stopped_at_twice_is_left_out_until_somebody_checks_again() {
    let rig = Rig::new(plain).await;
    let photo = picture(1);
    let id = rig.upload("a.png", &photo).await;
    rig.check("all").await;
    // As two runs of the server leave it, neither of which came past this picture.
    sqlx::query(
        "INSERT INTO smaller_tries (sha256, life, tries) SELECT sha256, 7, 2 FROM attachments",
    )
    .execute(&rig.pool)
    .await
    .unwrap();
    left_running(&rig, "").await;
    let said = rig.until("done").await;
    assert_eq!((&said["made"], &said["looked"]), (&json!(0), &json!(1)));
    assert_eq!((rig.fetch(&id).await.2, rig.seen().await), (photo, 0));
    assert_eq!(rig.make_smaller().await["made"], 1);
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM smaller_tries")
        .fetch_one(&rig.pool)
        .await
        .unwrap();
    assert_eq!(left, 0);
}
