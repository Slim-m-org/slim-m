// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A link to a gif was a moving picture on Discord, and is one here.

use axum::http::StatusCode;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_fake_discord::cdn::{file_bytes, gif_embed, signed};
use slimm_server::discord::import::Options;

use super::api::{ask, owner};
use super::world::{Side, about};

const CAT: &str = "https://klipy.com/gifs/a-cat-that-waves";
const DOG: &str = "https://tenor.com/view/dog-gif-123";
const VIDEOS: &str = "SELECT COUNT(*) FROM message_attachments ma
    JOIN attachments a ON a.sha256 = ma.sha256 WHERE a.content_type = 'video/mp4'";

async fn side(prefix: &str) -> Side {
    let spec = Spec {
        messages: 300,
        ..Spec::default()
    };
    Side::new(prefix, spec).await
}

/// Somebody posts a link that Discord shows as `embed`.
fn post(side: &Side, content: &str, embed: Value) -> u64 {
    let id = side.fake.say(side.fake.world().channels[6].id, 4, content);
    side.fake.change(id, json!({ "embeds": [embed] }));
    id
}

/// Whether `file` stands for `link` and says once how large it is.
fn is_waving(file: &Value, link: &str) -> bool {
    file["gif"] == json!({ "link": link }) && file["width"] == 498 && file["height"] == 280
}

/// A message as an app reads it.
pub async fn read(side: &Side, id: u64) -> Value {
    let token = owner(side).await;
    let channel = side
        .id(Kind::Channel, side.fake.world().channels[6].id)
        .await;
    let message = side.id(Kind::Message, id).await;
    let path = format!("/channels/{channel}/messages/{message}");
    let (status, body) = ask(side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    body
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_to_a_gif_brings_the_gif() {
    let side = side("import-gifs").await;
    let alone = post(&side, CAT, gif_embed(&side.base, CAT, ("7", "8")));
    let words = format!("look {DOG} at this");
    let within = post(&side, &words, gif_embed(&side.base, DOG, ("7", "8")));
    // Discord's own copy is not there any more, that of the gif service is.
    let elsewhere = post(&side, DOG, gif_embed(&side.base, DOG, ("away", "9")));
    let hidden = format!("do not look ||{CAT}||");
    let covered = post(&side, &hidden, gif_embed(&side.base, CAT, ("7", "8")));
    // Two bad moments of that service are no reason to go without it.
    side.fake
        .faults()
        .change(|plan| _ = plan.gifs_down_for.insert(9, 2));
    let report = side.copy(Options::default()).await;
    assert!(about(&report, "file_missing").is_empty(), "{report:?}");
    for (id, content, link) in [
        (alone, CAT, CAT),
        (within, words.as_str(), DOG),
        (elsewhere, DOG, DOG),
    ] {
        let message = read(&side, id).await;
        assert_eq!(message["content"], content);
        let file = &message["attachments"][0];
        assert_eq!(file["content_type"], "video/mp4", "{message}");
        assert!(is_waving(file, link), "{message}");
        assert!(file["spoiler"].is_null(), "{message}");
    }
    let message = read(&side, covered).await;
    assert_eq!(message["attachments"][0]["spoiler"], true, "{message}");
    assert_eq!(side.count(VIDEOS).await, 4);
    let files = "SELECT COUNT(*) FROM attachments WHERE content_type = 'video/mp4'";
    assert_eq!(side.count(files).await, 2, "the same gif is kept once");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_forward_carries_the_gif_from_discord_and_from_here() {
    let side = side("import-gifs-forward").await;
    let channel = side.fake.world().channels[6].id;
    let original = post(&side, CAT, gif_embed(&side.base, CAT, ("7", "8")));
    let there = side.fake.forward((channel, 5), (channel, original), CAT);
    let now = side.fake.message_now(channel, there).unwrap();
    let mut snapshots = now["message_snapshots"].clone();
    snapshots[0]["message"]["embeds"] = json!([gif_embed(&side.base, CAT, ("7", "8"))]);
    side.fake
        .change(there, json!({ "message_snapshots": snapshots }));
    side.copy(Options::default()).await;
    let message = read(&side, there).await;
    assert_eq!(message["forwarded"]["content"], CAT, "{message}");
    assert!(is_waving(&message["attachments"][0], CAT), "{message}");

    side.with_keeper().await;
    let token = owner(&side).await;
    let body = json!({
        "id": uuid::Uuid::now_v7(), "content": "",
        "attachment_ids": [message["attachments"][0]["id"]],
        "forwarded_from_id": side.id(Kind::Message, original).await,
    });
    let here = side.id(Kind::Channel, channel).await;
    let path = format!("/channels/{here}/messages");
    let (status, sent) = ask(&side, &token, ("POST", &path), body).await;
    assert!(status.is_success(), "{status} {sent}");
    assert!(is_waving(&sent["attachments"][0], CAT), "{sent}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gif_that_cannot_be_had_leaves_the_link_as_it_is() {
    let side = side("import-gifs-away").await;
    let gone = post(&side, CAT, gif_embed(&side.base, CAT, ("away", "away")));
    let mut strange = gif_embed(&side.base, DOG, ("away", "away"));
    strange["video"]["url"] = json!("https://nobody.example/gif.mp4");
    let strange = post(&side, DOG, strange);
    let mut page = gif_embed(&side.base, DOG, ("1", "1"));
    page["video"]["proxy_url"] = json!(format!("{}/cdn/external/1/page.html", side.base));
    page["video"]["url"] = page["video"]["proxy_url"].clone();
    let page = post(&side, DOG, page);
    side.copy(Options::default()).await;
    for (id, content) in [(gone, CAT), (strange, DOG), (page, DOG)] {
        let message = read(&side, id).await;
        assert_eq!(message["content"], content);
        assert_eq!(message["attachments"], json!([]), "{message}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn messages_copied_before_get_their_gifs_with_the_next_copy() {
    let side = side("import-gifs-before").await;
    let old = post(&side, CAT, gif_embed(&side.base, CAT, ("7", "8")));
    let edited = post(&side, DOG, gif_embed(&side.base, DOG, ("7", "8")));
    side.copy(Options::default()).await;
    // As a server without gifs left them.
    for sql in [
        "DELETE FROM message_attachments WHERE sha256 IN
            (SELECT sha256 FROM attachments WHERE content_type = 'video/mp4')",
        "DELETE FROM attachments WHERE content_type = 'video/mp4'",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    let words = "INSERT INTO message_edits (message_id, content, replaced_at) VALUES (?, 'old', 1)";
    sqlx::query(words)
        .bind(side.id(Kind::Message, edited).await)
        .execute(&side.pool)
        .await
        .unwrap();
    side.copy(Options::default()).await;
    let message = read(&side, old).await;
    assert_eq!(message["attachments"][0]["gif"]["link"], CAT, "{message}");
    assert_eq!(read(&side, edited).await["attachments"], json!([]));
    side.copy(Options::default()).await;
    assert_eq!(side.count(VIDEOS).await, 1, "a third copy brings no second");
}

/// A server with nothing to fetch but what a test posts.
pub async fn bare_side(prefix: &str) -> Side {
    let spec = Spec {
        messages: 100,
        files: false,
        ..Spec::default()
    };
    Side::new(prefix, spec).await
}

fn page(number: u64) -> String {
    format!("https://klipy.com/gifs/g-{number}")
}

/// Posts one gif of its own for each number, and gives each message with its number.
fn post_many(side: &Side, numbers: std::ops::Range<u64>) -> Vec<(u64, u64)> {
    let posted = numbers.map(|number| {
        let (page, video) = (page(number), number.to_string());
        let embed = gif_embed(&side.base, &page, (&video, &video));
        (post(side, &page, embed), number)
    });
    posted.collect()
}

/// Every message has its own gif and no other, and none was fetched twice.
async fn assert_each_has_its_own(side: &Side, posted: &[(u64, u64)]) {
    let held: Vec<(uuid::Uuid, String, Vec<u8>)> = sqlx::query_as(
        "SELECT message_id, gif_link, sha256 FROM message_attachments WHERE gif_link IS NOT NULL",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    let mut wrong = Vec::new();
    for (message, number) in posted {
        let bytes = Sha256::digest(file_bytes(*number, "gif.mp4")).to_vec();
        let own = (side.id(Kind::Message, *message).await, page(*number), bytes);
        if !held.contains(&own) {
            wrong.push(*number);
        }
    }
    let asked = side.fake.faults().gifs_asked();
    let twice = asked.values().filter(|asked| **asked > 1).count();
    assert_eq!((wrong, twice), (Vec::new(), 0));
    assert_eq!(held.len(), posted.len());
}

#[tokio::test(flavor = "multi_thread")]
async fn each_of_many_gifs_is_fetched_once() {
    let side = bare_side("import-gifs-many").await;
    let posted = post_many(&side, 1000..1200);
    let report = side.copy(Options::default()).await;
    assert_each_has_its_own(&side, &posted).await;
    assert!(about(&report, "same_file_twice").is_empty(), "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn each_gif_is_fetched_once_where_not_all_files_fit() {
    let side = bare_side("import-gifs-fit").await;
    let posted = post_many(&side, 1000..1200);
    let options = Options {
        files_that_fit: true,
        ..Options::default()
    };
    let report = side.copy(options).await;
    assert_each_has_its_own(&side, &posted).await;
    assert!(about(&report, "same_file_twice").is_empty(), "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn gifs_of_earlier_messages_never_land_on_new_ones() {
    let side = bare_side("import-gifs-mixed").await;
    let mut posted = post_many(&side, 1000..1060);
    let without = Options {
        files: false,
        ..Options::default()
    };
    side.copy(without).await;
    posted.extend(post_many(&side, 2000..2060));
    // Were one asked for again, its answer would come when others have taken its row.
    side.fake
        .faults()
        .change(|plan| plan.gifs_slow_again_ms = 4000);
    side.copy(Options::default()).await;
    assert_each_has_its_own(&side, &posted).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gif_service_that_refuses_does_not_stop_the_files() {
    let side = side("import-gifs-refused").await;
    // Discord has no copy of this one.
    let mut embed = gif_embed(&side.base, CAT, ("7", "7"));
    embed["video"]
        .as_object_mut()
        .unwrap()
        .remove("proxy_url")
        .unwrap();
    let refused = post(&side, CAT, embed);
    side.fake
        .faults()
        .change(|plan| _ = plan.gifs_refused_for.insert(7, 7200));
    side.copy(Options::default()).await;
    let message = read(&side, refused).await;
    assert_eq!(message["content"], CAT);
    assert_eq!(message["attachments"], json!([]), "{message}");
    assert_eq!(side.status().await.progress.files_waiting, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn old_gifs_do_not_take_the_room_of_newer_files() {
    let mut side = bare_side("import-gifs-room").await;
    // Room for some gifs of the size they are expected to have, and not for all.
    let room = 30 * 1024 * 1024;
    side.state.media = side.state.media.clone().with_total_ceiling(Some(room));
    post_many(&side, 1000..1040);
    let channel = side.fake.world().channels[6].id;
    let newest = side.fake.say(channel, 4, "the plan");
    let address = signed(&side.base, &format!("attachments/{channel}/77/plan.txt"));
    let file = json!({ "id": "77", "filename": "plan.txt", "size": 400, "url": address });
    side.fake.change(newest, json!({ "attachments": [file] }));
    let options = Options {
        files_that_fit: true,
        ..Options::default()
    };
    side.copy(options).await;
    let message = read(&side, newest).await;
    let name = &message["attachments"][0]["filename"];
    assert_eq!(name, "plan.txt", "{message}");
}

/// The row of a gif goes while the gif is on its way for the `asked`th time, and another message's
/// file gets the number. The gif itself answers after it was `down_for` so many times.
async fn row_taken_meanwhile(prefix: &str, down_for: u32, asked: u64) {
    let side = bare_side(prefix).await;
    let old = post_many(&side, 1..2)[0].0;
    let new = side.fake.say(side.fake.world().channels[6].id, 4, "hello");
    side.fake.faults().change(|plan| {
        plan.gifs_down_for.insert(1, down_for);
        plan.gifs_slow_again_ms = 3000;
    });
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.until(|status| {
        let now = side.fake.faults().gifs_asked().get(&1).copied();
        assert_eq!(status.state, "running", "asked for {now:?} times");
        now == Some(asked)
    })
    .await;
    let taken = "UPDATE discord_import_files SET message_id = ?, gif_link = ?, tries = 0,
        address = replace(address, '/1/', '/2/'), gif_elsewhere = NULL WHERE message_id = ?";
    let taken = sqlx::query(taken)
        .bind(side.id(Kind::Message, new).await)
        .bind(page(2))
        .bind(side.id(Kind::Message, old).await);
    let taken = taken.execute(&side.pool).await.unwrap();
    assert_eq!(taken.rows_affected(), 1);
    let report = side.done().await.report.unwrap().differences;
    assert!(about(&report, "same_file_twice").is_empty(), "{report:?}");
    assert_eq!(read(&side, old).await["attachments"], json!([]));
    let held: Vec<(String, Vec<u8>)> = sqlx::query_as(
        "SELECT gif_link, sha256 FROM message_attachments WHERE gif_link IS NOT NULL",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    let own = Sha256::digest(file_bytes(2, "gif.mp4")).to_vec();
    assert_eq!(held, [(page(2), own)]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gif_that_comes_late_never_goes_to_whoever_has_its_number_now() {
    row_taken_meanwhile("import-gifs-late", 1, 2).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gif_that_fails_late_does_not_count_against_whoever_has_its_number_now() {
    row_taken_meanwhile("import-gifs-late-fail", 99, 3).await;
}
