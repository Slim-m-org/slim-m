// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Links to files in Discord's own store, which run out: the file comes along and the link goes.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::cdn::signed;
use slimm_server::discord::import::Options;

use super::api::{ask, owner};
use super::gifs::{bare_side, read};
use super::world::{Side, about};

/// Where the pretend Discord counts the lists of addresses it was given.
const FRESH: &str = "attachments/refresh-urls";

/// The address of a file somebody uploaded in another server, long ago.
pub(super) fn old(side: &Side, (id, name): (u64, &str)) -> String {
    let base = &side.base;
    format!("{base}/cdn/attachments/999/{id}/{name}?ex=65d903de&is=65c68ede&hm=2481f3&")
}

pub(super) fn channel(side: &Side) -> u64 {
    side.fake.world().channels[6].id
}

pub(super) fn say(side: &Side, content: &str) -> u64 {
    side.fake.say(channel(side), 4, content)
}

pub(super) fn lists_asked(side: &Side) -> u64 {
    side.fake.asked().get(FRESH).copied().unwrap_or(0)
}

/// What a message says and the names of its files.
pub(super) async fn held(side: &Side, id: u64) -> (String, Vec<String>) {
    let message = read(side, id).await;
    let files = message["attachments"].as_array().unwrap().iter();
    let names = files.map(|file| file["filename"].as_str().unwrap().to_owned());
    let names = names.collect();
    (message["content"].as_str().unwrap().to_owned(), names)
}

pub(super) async fn assert_held(side: &Side, id: u64, content: &str, files: &[&str]) {
    let (said, names) = held(side, id).await;
    assert_eq!((said.as_str(), names), (content, owned(files)));
}

fn owned(names: &[&str]) -> Vec<String> {
    names.iter().map(|name| (*name).to_owned()).collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_to_a_file_that_ran_out_brings_the_file() {
    let side = bare_side("import-links").await;
    let cat = old(&side, (71, "cat.png"));
    let film = old(&side, (72, "SPOILER_film.mp4")).replace("/cdn/", "/media/");
    let film = format!("{film}=&format=webp&width=400");
    let song = old(&side, (73, "song.ogg"));
    let notes = old(&side, (74, "notes.txt"));
    let alone = say(&side, &cat);
    let hidden = say(&side, &format!("|| {film} ||"));
    let words = format!("look: {cat}, and <{song}>.");
    let within = say(&side, &words);
    let several = say(&side, &format!("{notes}\n<{cat}>"));
    let code = format!("`{cat}`");
    let as_code = say(&side, &code);
    let report = side.copy(Options::default()).await;
    assert!(about(&report, "file_missing").is_empty(), "{report:?}");
    assert_held(&side, alone, "", &["cat.png"]).await;
    assert_held(&side, hidden, "", &["film.mp4"]).await;
    assert_held(&side, within, &words, &["cat.png", "song.ogg"]).await;
    assert_held(&side, several, "", &["notes.txt", "cat.png"]).await;
    assert_held(&side, as_code, &code, &[]).await;
    let file = |message: Value| message["attachments"][0].clone();
    let cat = file(read(&side, alone).await);
    assert_eq!(cat["content_type"], "image/png");
    assert!(cat["spoiler"].is_null(), "{cat}");
    let film = file(read(&side, hidden).await);
    assert_eq!(
        (&film["content_type"], &film["spoiler"]),
        (&json!("video/mp4"), &json!(true))
    );
    let files = "SELECT COUNT(DISTINCT sha256) FROM copied_files";
    assert_eq!(side.count(files).await, 4, "each file is kept once");
    assert_eq!(lists_asked(&side), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn many_links_are_renewed_by_the_list_and_an_odd_one_keeps_none_from_coming() {
    let side = bare_side("import-links-many").await;
    let name = |id: u64| format!("f-{id}.txt");
    let said = (1000..1120).map(|id| (id, say(&side, &old(&side, (id, &name(id))))));
    let said: Vec<(u64, u64)> = said.collect();
    side.fake
        .faults()
        .change(|plan| _ = plan.odd_addresses.insert(1042));
    let report = side.copy(Options::default()).await;
    assert_eq!(about(&report, "file_missing"), [name(1042)]);
    let bare = "SELECT COUNT(*) FROM messages m JOIN message_attachments a ON a.message_id = m.id
                 WHERE m.content = '' AND a.filename LIKE 'f-%.txt'";
    assert_eq!(side.count(bare).await, 119);
    let (_, first) = said[0];
    assert_held(&side, first, "", &[&name(1000)]).await;
    // Three lists, and the one with the odd address in halves, each time it is tried.
    assert!(lists_asked(&side) < 40, "{}", lists_asked(&side));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_whose_file_is_gone_stays_and_says_so() {
    let side = bare_side("import-links-gone").await;
    side.fake
        .faults()
        .change(|plan| _ = plan.gone_files.insert(71));
    let (gone, here) = (old(&side, (71, "cat.png")), old(&side, (72, "dog.png")));
    let both = say(&side, &format!("{gone} {here}"));
    let report = side.copy(Options::default()).await;
    assert_eq!(about(&report, "file_missing"), ["cat.png"]);
    let content = format!("{gone}\n_cat.png could not be copied from Discord_");
    assert_held(&side, both, &content, &["dog.png"]).await;
    // It was only away for a while.
    side.fake.faults().change(|plan| plan.gone_files.clear());
    side.copy(Options::default()).await;
    assert_held(&side, both, "", &["cat.png", "dog.png"]).await;
}

/// Somebody uploads a file, and somebody else links to it once the address ran out.
pub(super) fn upload_and_link(side: &Side) -> (u64, u64) {
    let upload = say(side, "the plan");
    let address = signed(&side.base, "attachments/999/77/plan.txt");
    let file = json!({ "id": "77", "filename": "plan.txt", "size": 400, "url": address });
    side.fake.change(upload, json!({ "attachments": [file] }));
    (upload, say(side, &old(side, (77, "plan.txt"))))
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_to_a_file_of_the_same_copy_uses_the_one_that_is_here() {
    let side = bare_side("import-links-own").await;
    let (upload, link) = upload_and_link(&side);
    // Nobody has to be asked for it.
    side.fake
        .faults()
        .change(|plan| plan.no_fresh_addresses = true);
    side.copy(Options::default()).await;
    assert_held(&side, upload, "the plan", &["plan.txt"]).await;
    assert_held(&side, link, "", &["plan.txt"]).await;
    assert_eq!((side.fake.files_served(), lists_asked(&side)), (1, 0));
}

#[tokio::test(flavor = "multi_thread")]
async fn it_uses_that_one_too_where_not_all_files_fit() {
    let side = bare_side("import-links-own-fit").await;
    let (upload, link) = upload_and_link(&side);
    side.fake
        .faults()
        .change(|plan| plan.no_fresh_addresses = true);
    let options = Options {
        files_that_fit: true,
        ..Options::default()
    };
    let report = side.copy(options).await;
    assert!(about(&report, "file_missing").is_empty(), "{report:?}");
    assert_held(&side, upload, "the plan", &["plan.txt"]).await;
    assert_held(&side, link, "", &["plan.txt"]).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_newest_linked_files_come_where_not_all_fit() {
    let mut side = bare_side("import-links-room").await;
    // Room for one of the size they are expected to have.
    let room = 8 * 1024 * 1024;
    side.state.media = side.state.media.clone().with_total_ceiling(Some(room));
    let link = old(&side, (71, "cat.png"));
    let older = say(&side, &link);
    let newer = say(&side, &old(&side, (72, "dog.png")));
    let options = Options {
        files_that_fit: true,
        ..Options::default()
    };
    let report = side.copy(options).await;
    assert_eq!(about(&report, "files_left_out").len(), 1, "{report:?}");
    assert_held(&side, newer, "", &["dog.png"]).await;
    assert_held(&side, older, &link, &[]).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_gate_that_renews_nothing_still_lets_through_what_discord_shows() {
    let side = bare_side("import-links-gate").await;
    side.fake
        .faults()
        .change(|plan| plan.no_fresh_addresses = true);
    let shown = say(&side, &old(&side, (71, "cat.png")));
    let fresh = signed(&side.base, "attachments/999/71/cat.png");
    let embed = json!({ "type": "image", "url": fresh, "thumbnail": { "url": fresh } });
    side.fake.change(shown, json!({ "embeds": [embed] }));
    let link = old(&side, (72, "notes.txt"));
    let bare = say(&side, &link);
    let report = side.copy(Options::default()).await;
    assert_held(&side, shown, "", &["cat.png"]).await;
    assert_eq!(about(&report, "file_missing"), ["notes.txt"]);
    // Discord still has it, so the message does not say that it is lost.
    assert_held(&side, bare, &link, &[]).await;
    // The gate learned it, and the next copy brings the rest.
    side.fake
        .faults()
        .change(|plan| plan.no_fresh_addresses = false);
    side.copy(Options::default()).await;
    assert_held(&side, bare, "", &["notes.txt"]).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_linked_file_larger_than_this_server_takes_stays_a_link() {
    let mut side = bare_side("import-links-large").await;
    side.state.media = side.state.media.clone().with_attachment_max(20);
    let link = old(&side, (74, "notes.txt"));
    let large = say(&side, &link);
    let report = side.copy(Options::default()).await;
    assert!(about(&report, "file_missing").contains(&"notes.txt"));
    let content = format!("{link}\n_notes.txt could not be copied from Discord_");
    assert_held(&side, large, &content, &[]).await;
}

/// Everything is as a server left it that did not know of these links.
async fn forget_files(side: &Side, messages: &[(u64, &str)]) {
    for (message, content) in messages {
        let id = side.id(Kind::Message, *message).await;
        for sql in [
            "DELETE FROM message_attachments WHERE message_id = ?1",
            "DELETE FROM imported_message_extras WHERE message_id = ?1",
            "DELETE FROM message_ops WHERE message_id = ?1",
        ] {
            sqlx::query(sql).bind(id).execute(&side.pool).await.unwrap();
        }
        sqlx::query("UPDATE messages SET content = ? WHERE id = ?")
            .bind(content)
            .bind(id)
            .execute(&side.pool)
            .await
            .unwrap();
    }
    let files = "DELETE FROM attachments WHERE sha256 IN (SELECT sha256 FROM copied_files)";
    sqlx::query(files).execute(&side.pool).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn messages_copied_before_get_the_files_once_and_nobody_elses_do() {
    let side = bare_side("import-links-before").await;
    let cat = old(&side, (71, "cat.png"));
    let words = format!("look {cat}");
    let (alone, within) = (say(&side, &cat), say(&side, &words));
    let edited = say(&side, &cat);
    side.copy(Options::default()).await;
    forget_files(&side, &[(alone, &cat), (within, &words), (edited, &cat)]).await;
    sqlx::query(
        "INSERT INTO message_edits (message_id, content, replaced_at) VALUES (?, 'old', 1)",
    )
    .bind(side.id(Kind::Message, edited).await)
    .execute(&side.pool)
    .await
    .unwrap();
    // Somebody here writes the same.
    side.with_keeper().await;
    let token = owner(&side).await;
    let here = side.id(Kind::Channel, channel(&side)).await;
    let path = format!("/channels/{here}/messages");
    let body = json!({ "id": uuid::Uuid::now_v7(), "content": cat });
    let (status, typed) = ask(&side, &token, ("POST", &path), body).await;
    assert!(status.is_success(), "{status} {typed}");

    side.copy(Options::default()).await;
    assert_held(&side, alone, "", &["cat.png"]).await;
    assert_held(&side, within, &words, &["cat.png"]).await;
    assert_held(&side, edited, &cat, &[]).await;
    let told = "SELECT COUNT(DISTINCT message_id) FROM message_ops";
    assert_eq!(side.count(told).await, 2, "open apps hear of the files");
    let path = format!("{path}/{}", typed["id"].as_str().unwrap());
    let (status, typed) = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        (&typed["content"], &typed["attachments"]),
        (&json!(cat), &json!([]))
    );

    let asked = (lists_asked(&side), side.fake.files_served());
    let report = side.copy(Options::default()).await;
    assert_eq!((lists_asked(&side), side.fake.files_served()), asked);
    let twice = about(&report, "same_file_twice");
    assert!(twice.is_empty(), "asked for once more: {report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_edit_on_discord_does_not_bring_the_link_back() {
    let side = bare_side("import-links-edited").await;
    let cat = old(&side, (71, "cat.png"));
    let (same, other) = (say(&side, &cat), say(&side, &cat));
    side.copy(Options::default()).await;
    let served = side.fake.files_served();
    let words = format!("look {cat}");
    side.fake.rewrite(same, json!({ "content": cat }));
    side.fake.rewrite(other, json!({ "content": words }));
    side.copy(Options::default()).await;
    assert_held(&side, same, "", &["cat.png"]).await;
    assert_held(&side, other, &words, &["cat.png"]).await;
    assert_eq!(side.fake.files_served(), served);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_forwarded_link_brings_the_file_as_well() {
    let side = bare_side("import-links-forward").await;
    let cat = old(&side, (71, "cat.png"));
    let original = say(&side, &cat);
    let place = channel(&side);
    let forward = side.fake.forward((place, 5), (place, original), &cat);
    side.copy(Options::default()).await;
    let message = read(&side, forward).await;
    assert_eq!(message["forwarded"]["content"], "", "{message}");
    assert_held(&side, forward, "", &["cat.png"]).await;
}
