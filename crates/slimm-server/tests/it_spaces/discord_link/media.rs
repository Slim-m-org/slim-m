// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files and polls cross in both directions.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use tower::ServiceExt;
use uuid::Uuid;

use super::world::{Linked, Member, number, until};

pub async fn upload(link: &Linked, who: &Member, name: &str, bytes: Vec<u8>) -> Value {
    let request = Request::builder()
        .method("POST")
        .uri(format!("/attachments?filename={name}"))
        .header("authorization", format!("Bearer {}", who.token))
        .header("content-type", "application/octet-stream")
        .body(Body::from(bytes))
        .unwrap();
    let router = slimm_server::http::router(link.side.state.clone());
    let answer = router.oneshot(request).await.unwrap();
    assert_eq!(answer.status(), StatusCode::CREATED);
    let body = axum::body::to_bytes(answer.into_body(), 1 << 20).await;
    serde_json::from_slice(&body.unwrap()).unwrap()
}

/// Names and sizes of the files of a message here.
pub async fn files(link: &Linked, id: Uuid) -> Vec<(String, i64)> {
    let store = &link.side.state.store;
    let of = store
        .attachments_for_messages(&[slimm_server::ids::MessageId(id)])
        .await
        .unwrap();
    let of = of.into_iter().flat_map(|(_, files)| files);
    of.map(|file| (file.filename, file.size)).collect()
}

/// A file somebody there sends with a message, and its size.
pub fn file_there(link: &Linked, channel: u64, name: &str) -> (Value, i64) {
    let id = link.fake().new_id();
    let size = slimm_fake_discord::cdn::file_bytes(id, name).len();
    let path = format!("attachments/{channel}/{id}/{name}");
    let url = slimm_fake_discord::cdn::signed(link.fake().base(), &path);
    let file = json!({ "id": id.to_string(), "filename": name, "size": size, "url": url,
        "content_type": "application/octet-stream" });
    (file, size as i64)
}

#[tokio::test(flavor = "multi_thread")]
async fn files_cross_both_ways() {
    let link = Linked::new("link-files").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;

    let bytes = b"words in a file".repeat(1000);
    let file = upload(&link, &ann, "notes.txt", bytes.clone()).await;
    let here = link.here(general).await;
    let parts = json!({ "content": "a file", "attachment_ids": [file["id"]] });
    let mine = link.say_in(&ann, here, parts).await;
    let there = link.there(general, "a file").await;
    let file = &there["attachments"][0];
    assert_eq!(file["filename"], "notes.txt", "{there}");
    let id = file["id"].as_str().unwrap().parse().unwrap();
    assert_eq!(link.fake().upload(id), Some(bytes));

    let (file, size) = file_there(&link, general, "theirs.bin");
    let parts = json!({ "content": "look at this", "attachments": [file] });
    let said = link.fake().post(general, 5, parts);
    let copy = link.copy_of(said).await;
    until("the file here", async || {
        (files(&link, copy).await == [("theirs.bin".to_owned(), size)]).then_some(())
    })
    .await;

    // Taken back on one side, it is gone with its message on the other.
    link.fake().delete(general, number(&there));
    link.until_words(mine, None).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_file_discord_does_not_take_is_named() {
    let link = Linked::new("link-large-file").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let file = upload(&link, &ann, "film.bin", vec![7; 11 << 20]).await;
    let here = link.here(general).await;
    let parts = json!({ "content": "a film", "attachment_ids": [file["id"]] });
    link.say_in(&ann, here, parts).await;
    let there = until("the message there", async || {
        let mut all = link.new_there(general).into_iter();
        all.find(|m| {
            m["content"]
                .as_str()
                .is_some_and(|c| c.starts_with("a film"))
        })
    })
    .await;
    let words = there["content"].as_str().unwrap();
    assert!(words.contains("film.bin (11.0 MB) is too large"), "{words}");
    assert_eq!(there["attachments"], json!([]));
}

#[tokio::test(flavor = "multi_thread")]
async fn polls_cross_and_their_votes_are_counted() {
    let link = Linked::new("link-polls").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let path = format!("/channels/{}/messages/polls", link.here(general).await);
    let body = json!({ "id": Uuid::now_v7(), "question": "Tea?", "options": ["yes", "no"] });
    let (status, answer) = link.ask(&ann, ("POST", &path), body).await;
    assert!(status.is_success(), "{status} {answer}");
    let there = until("the poll there", async || {
        let mut all = link.new_there(general).into_iter();
        all.find(|m| m["poll"]["question"]["text"] == "Tea?")
    })
    .await;
    assert_eq!(there["poll"]["answers"].as_array().unwrap().len(), 2);

    let answers = json!([
        { "answer_id": 1, "poll_media": { "text": "red" } },
        { "answer_id": 2, "poll_media": { "text": "blue" } },
    ]);
    let poll = |votes: u64| {
        json!({ "question": { "text": "Which?" }, "answers": answers, "expiry": null,
            "allow_multiselect": false, "layout_type": 1, "results": { "is_finalized": false,
                "answer_counts": [{ "id": 2, "count": votes, "me_voted": false }] } })
    };
    let said = link.fake().post(general, 5, json!({ "poll": poll(0) }));
    let copy = link.copy_of(said).await;
    let shown = async || {
        let id = slimm_server::ids::MessageId(copy);
        let store = &link.side.state.store;
        store.poll_for_message(id, ann.id).await.unwrap()
    };
    let here = until("the poll here", async || shown().await).await;
    assert_eq!((here.question.as_str(), here.options.len()), ("Which?", 2));
    link.fake()
        .touch((general, said), |value| value["poll"] = poll(3));
    let who = link.fake().world().people.id(6).to_string();
    let vote = json!({ "channel_id": general.to_string(), "message_id": said.to_string(),
        "user_id": who, "answer_id": 2 });
    link.fake().tell("MESSAGE_POLL_VOTE_ADD", vote);
    until("three votes", async || {
        shown().await.filter(|poll| poll.options[1].votes == 3)
    })
    .await;
}
