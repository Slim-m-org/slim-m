// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may start, stop and check again, and which files a check of the copied ones is about
//! (decision 0180).

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::{Kind, Snowflake};

use super::compression::{noisy_photo, png_of};
use super::smaller_files::{Rig, picture, plain, sealed};

#[tokio::test]
async fn a_start_is_only_for_the_check_that_was_seen() {
    let rig = Rig::new(plain).await;
    rig.upload("a.png", &picture(1)).await;
    let seen = rig.check("copied").await["turn"].clone();
    // Somebody else checks all of them meanwhile.
    rig.check("all").await;
    let (status, _) = rig.post("start", json!({ "turn": seen })).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(rig.state().await["state"], "checked");
    rig.start().await;
    assert_eq!(rig.until("done").await["made"], 1);
}

#[tokio::test]
async fn a_check_can_be_stopped_and_begun_again() {
    let rig = Rig::new(plain).await;
    for number in 0..30 {
        rig.put(&picture(number)).await;
    }
    let (status, _) = rig.post("check", json!({"scope": "all"})).await;
    assert_eq!(status, StatusCode::ACCEPTED);
    let (status, said) = rig.post("pause", json!({})).await;
    assert_eq!((status, &said["state"]), (StatusCode::OK, &Value::Null));
    assert_eq!(said["found"], Value::Null);
    let start = json!({ "turn": said["turn"] });
    assert_eq!(rig.post("start", start).await.0, StatusCode::CONFLICT);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert_eq!(rig.state().await["state"], Value::Null, "it stays stopped");
    assert_eq!(rig.check("all").await["found"]["tried"], 30);
}

#[tokio::test]
async fn a_paused_pass_can_be_checked_again_with_other_files() {
    let rig = Rig::new(plain).await;
    for number in 0..12 {
        rig.put(&picture(number)).await;
    }
    rig.check("all").await;
    rig.start().await;
    while rig.store.smaller_pass().await.unwrap().unwrap().made < 1 {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    assert_eq!(rig.post("pause", json!({})).await.0, StatusCode::OK);
    assert_eq!(rig.check("copied").await["found"]["tried"], 0);
    rig.check("all").await;
    rig.start().await;
    rig.until("done").await;
    let small = rig
        .files()
        .iter()
        .filter(|it| it.ends_with(".small"))
        .count();
    assert_eq!((small, rig.files().len()), (12, 12));
}

/// Whoever worked before a pause may still be at a picture when the next one begins with it.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn pausing_and_going_on_at_once_makes_every_picture_once() {
    for media in [plain, sealed] {
        let rig = Rig::new(media).await;
        let mut files = Vec::new();
        for number in 0..8 {
            let bytes = picture(number);
            files.push((rig.put(&bytes).await, bytes.len()));
        }
        rig.check("all").await;
        for _ in 0..60 {
            let Some(pass) = rig.store.smaller_pass().await.unwrap() else {
                break;
            };
            if json!(pass.state) == "done" {
                break;
            }
            let turn = json!({ "turn": pass.turn });
            rig.ask(&rig.admin, "POST", "/space/storage/smaller/start", turn)
                .await;
            tokio::time::sleep(Duration::from_millis(7)).await;
            sqlx::query("UPDATE make_smaller SET state = 'paused' WHERE state = 'running'")
                .execute(&rig.pool)
                .await
                .unwrap();
        }
        // Everybody who still works finishes.
        tokio::time::sleep(Duration::from_secs(1)).await;
        let paused = rig.store.smaller_pass().await.unwrap().unwrap();
        if json!(paused.state) == "paused" {
            let begun = "UPDATE make_smaller SET state = 'checked' WHERE id = 1 RETURNING turn";
            sqlx::query(begun).execute(&rig.pool).await.unwrap();
            rig.make_smaller().await;
        }
        assert_eq!(rig.files().len(), 8, "{:?}", rig.files());
        for (id, sent) in &files {
            let bytes = rig.media.read_attachment(id).await.unwrap();
            assert!(bytes.len() < *sent);
            assert!(image::load_from_memory(&bytes).is_ok());
        }
        let row = rig.store.smaller_pass().await.unwrap().unwrap();
        assert!(row.made <= 8 && row.looked <= 8, "{row:?}");
    }
}

/// Waits until so many pictures are being worked on.
async fn at_work(rig: &Rig, pictures: i64) {
    for _ in 0..3000 {
        let now = sqlx::query_scalar("SELECT COUNT(*) FROM smaller_tries");
        let now: i64 = now.fetch_one(&rig.pool).await.unwrap();
        if now == pictures {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("never {pictures} at work");
}

#[tokio::test]
async fn whoever_is_at_a_picture_when_another_turn_begins_leaves_it_to_that_one() {
    for media in [plain, sealed] {
        let rig = Rig::new(media).await;
        let sent = png_of(&noisy_photo(1200, 900));
        let id = rig.put(&sent).await;
        rig.check("all").await;
        rig.start().await;
        at_work(&rig, 1).await;
        let other = "UPDATE make_smaller SET turn = turn + 1, state = 'paused'";
        sqlx::query(other).execute(&rig.pool).await.unwrap();
        at_work(&rig, 0).await;
        tokio::time::sleep(Duration::from_millis(500)).await;

        let row = rig.store.smaller_pass().await.unwrap().unwrap();
        assert_eq!((row.looked, row.made), (0, 0));
        assert_eq!(rig.media.read_attachment(&id).await.unwrap(), sent);
        assert_eq!(rig.files().len(), 1, "{:?}", rig.files());
        rig.start().await;
        assert_eq!(rig.until("done").await["made"], 1);
    }
}

/// Marks the message as one that came with a copied server.
async fn as_copied(rig: &Rig, message: &str, number: u64) {
    let key = rig.store.discord_key().await.unwrap();
    let id = Snowflake((1_700_000_000_000 - 1_420_070_400_000 + number) << 22);
    let imported = id.imported_uuid(Kind::Message, &key);
    let message = uuid::Uuid::parse_str(message).unwrap();
    let mut conn = rig.pool.acquire().await.unwrap();
    let mut run = async |sql: &'static str| {
        let query = sqlx::query(sql).bind(imported).bind(message);
        query.execute(&mut *conn).await.unwrap();
    };
    // The old id stands in other tables too, which do not matter here.
    run("PRAGMA foreign_keys = OFF").await;
    run("UPDATE messages SET id = ?1 WHERE id = ?2").await;
    run("UPDATE message_attachments SET message_id = ?1 WHERE message_id = ?2").await;
    run("PRAGMA foreign_keys = ON").await;
}

async fn nobody_uploaded(rig: &Rig, id: &str) {
    sqlx::query("DELETE FROM attachment_uploaders WHERE sha256 = ?")
        .bind(slimm_server::media::from_hex(id).unwrap())
        .execute(&rig.pool)
        .await
        .unwrap();
}

#[tokio::test]
async fn copied_files_only_are_those_that_nothing_but_copied_messages_carry() {
    let rig = Rig::new(plain).await;
    let own = rig.upload("own.png", &picture(1)).await;
    rig.send(json!({ "attachment_ids": [own] })).await;
    let copied = rig.upload("copied.png", &picture(2)).await;
    let message = rig.send(json!({ "attachment_ids": [copied] })).await;
    as_copied(&rig, &message, 1).await;
    nobody_uploaded(&rig, &copied).await;
    // Copied, and uploaded here as well.
    let both = rig.upload("both.png", &picture(3)).await;
    let message = rig.send(json!({ "attachment_ids": [both] })).await;
    as_copied(&rig, &message, 2).await;
    // Of an account that is deleted: nobody is named as the one who uploaded it any more.
    let left = rig.upload("left.png", &picture(4)).await;
    rig.send(json!({ "attachment_ids": [left] })).await;
    nobody_uploaded(&rig, &left).await;

    let said = rig.check("copied").await;
    assert_eq!(said["found"]["pictures"]["files"], 1);
    rig.start().await;
    assert_eq!(rig.until("done").await["made"], 1);
    assert!(rig.stored_bytes(&copied).await < picture(2).len());
    for id in [own, both, left] {
        assert_eq!(rig.fetch(&id).await.1, "image/png");
    }
}
