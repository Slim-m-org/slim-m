// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a message and the report say about files that could not be fetched.

use axum::http::{Method, StatusCode};
use serde_json::{Value, json};
use slimm_fake_slack::small;
use slimm_server::ids::UserId;

use super::world::Desk;
use crate::support::overwrite_harness::KNOWN_PASSWORD;

/// One day in `general` with these messages, on top of the small workspace.
pub(super) fn export(desk: &Desk, day: Value) -> Vec<u8> {
    let mut files = small::export(&desk.at, false);
    files.push(("general/2023-11-15.json".to_owned(), day));
    small::packed(&files)
}

/// A file whose link answers as `key` and `id` say: "expired" signs in, "GONE" is a 404.
pub(super) fn file(desk: &Desk, id: &str, name: &str, key: &str) -> Value {
    let url = format!("{}/files-pri/{id}/{name}?t=xoxe-{key}", desk.at);
    json!({ "id": id, "name": name, "size": 400, "mode": "hosted", "url_private_download": url })
}

pub(super) fn message(at: i64, text: &str, files: Vec<Value>) -> Value {
    let ts = format!("{}.000100", 1_700_050_000 + at);
    json!({ "type": "message", "user": "U0BEN", "text": text, "ts": ts, "files": files })
}

async fn last(desk: &Desk, n: usize) -> Vec<String> {
    let all = desk.said("general").await;
    all[all.len() - n..]
        .iter()
        .map(|row| row.1.clone())
        .collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn the_message_names_what_could_not_be_copied_until_a_newer_export_brings_it() {
    let desk = Desk::new("slack-lost-named").await;
    let day = |key: &str| {
        let many: Vec<Value> = (0..17)
            .map(|n| file(&desk, &format!("F0MANY{n}"), &format!("{n}.txt"), key))
            .collect();
        json!([
            message(0, "", vec![file(&desk, "F0NOTES", "notes.txt", key)]),
            message(
                10,
                "both",
                vec![
                    file(&desk, "F0A", "a.txt", key),
                    file(&desk, "F0B", "b.txt", "made-up")
                ]
            ),
            message(20, "", many),
        ])
    };
    desk.copy(&export(&desk, day("expired"))).await;
    assert_eq!(
        last(&desk, 3).await,
        [
            "_notes.txt could not be copied from Slack_",
            "both\n_a.txt could not be copied from Slack_",
            "_0.txt, 1.txt, 2.txt, 3.txt, 4.txt and 12 more could not be copied from Slack_",
        ]
    );
    desk.copy(&export(&desk, day("made-up"))).await;
    assert_eq!(last(&desk, 3).await, ["", "both", ""]);
    let attached = "SELECT COUNT(*) FROM message_attachments WHERE filename = 'notes.txt'";
    assert_eq!(desk.count(attached).await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_newer_edit_keeps_the_note_while_the_file_is_still_missing() {
    let desk = Desk::new("slack-lost-edited").await;
    let day = |text: &str, edited: bool| {
        let mut one = message(
            0,
            text,
            vec![file(&desk, "F0NOTES", "notes.txt", "expired")],
        );
        if edited {
            one["edited"] = json!({ "user": "U0BEN", "ts": "1700060000.000100" });
        }
        json!([one])
    };
    desk.copy(&export(&desk, day("here", false))).await;
    desk.copy(&export(&desk, day("there", true))).await;
    assert_eq!(
        last(&desk, 1).await,
        ["there\n_notes.txt could not be copied from Slack_"]
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_is_removed_leaves_the_note_and_takes_their_name() {
    let desk = Desk::new("slack-lost-removed").await;
    let day = json!([message(
        0,
        "ask <@U0ANN>",
        vec![file(&desk, "F0NOTES", "notes.txt", "expired")]
    )]);
    desk.copy(&export(&desk, day)).await;
    let ann: UserId = sqlx::query_scalar("SELECT id FROM users WHERE username = 'ann@slack'")
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    let path = format!("/discord-import/people/{ann}");
    let (status, answer) = desk
        .ask((Method::DELETE.as_str(), &path), Value::Null)
        .await;
    assert!(
        status == StatusCode::NO_CONTENT || status == StatusCode::ACCEPTED,
        "{status} {answer}"
    );
    let began = std::time::Instant::now();
    let named =
        "SELECT COUNT(*) FROM messages WHERE content LIKE 'ask %ann%' AND deleted_at IS NULL";
    while desk.count(named).await > 0 {
        assert!(began.elapsed().as_secs() < 30, "still named");
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(
        last(&desk, 1).await,
        ["ask \\@Deleted user\n_notes.txt could not be copied from Slack_"]
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn the_report_counts_every_file_and_gives_each_its_own_reason() {
    let desk = Desk::new("slack-lost-report").await;
    let mut day: Vec<Value> = (0..230)
        .map(|n| {
            message(
                n * 2,
                "",
                vec![file(&desk, &format!("F0X{n}"), "image.png", "expired")],
            )
        })
        .collect();
    day.push(message(
        1000,
        "",
        vec![file(&desk, "F0GONE9", "image.png", "made-up")],
    ));
    let done = desk.copy(&export(&desk, json!(day))).await;
    let all = done["report"]["differences"].as_array().unwrap();
    let found: Vec<(&str, &str, &str, i64)> = all
        .iter()
        .filter(|d| d["kind"] == "files_failed" || d["kind"] == "file_missing")
        .map(|d| {
            let text = |key: &str| d[key].as_str().unwrap();
            (
                text("kind"),
                text("subject"),
                text("detail"),
                d["count"].as_i64().unwrap(),
            )
        })
        .collect();
    let expired = "the link in the export has expired. Make a new export and copy again";
    let gone = "Slack does not have this any more";
    assert_eq!(
        found,
        [
            // lost.txt of the small workspace is a 404 as well.
            ("files_failed", "files", "could not be copied", 232),
            ("file_missing", "image.png", expired, 230),
            ("file_missing", "image.png", gone, 1),
            ("file_missing", "lost.txt", gone, 1),
        ]
    );
}

/// A new member who is Ben after a claim code, and their token.
async fn claims_ben(desk: &Desk) -> String {
    let store = &desk.state.store;
    let hash = desk.state.auth.hash_password(KNOWN_PASSWORD.to_owned());
    sqlx::query("UPDATE users SET password_hash = ? WHERE id = ?")
        .bind(hash.await.unwrap())
        .bind(desk.owner)
        .execute(&desk.pool)
        .await
        .unwrap();
    let ben: UserId = sqlx::query_scalar("SELECT id FROM users WHERE username = 'ben@slack'")
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    let member = store.create_user("benjamin", "Benjamin").await.unwrap().id;
    let path = format!("/discord-import/people/{ben}/claim-code");
    let password = json!({ "password": KNOWN_PASSWORD });
    let (status, issued) = desk.ask(("POST", &path), password).await;
    assert_eq!(status, StatusCode::OK, "{issued}");
    let token = store
        .open_session(member, "cli")
        .await
        .unwrap()
        .access_token;
    let code = json!({ "code": issued["code"] });
    let (status, claimed) = desk
        .ask_as(&token, ("POST", "/me/discord-claim"), code)
        .await;
    assert!(status.is_success(), "{status} {claimed}");
    let written = "SELECT COUNT(*) FROM messages m JOIN users u ON u.id = m.author_id
                    WHERE u.username = 'ben@slack'";
    let began = std::time::Instant::now();
    while desk.count(written).await > 0 {
        assert!(began.elapsed().as_secs() < 30, "not claimed");
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    token
}

/// A copy made before there were notes, then claimed and edited, then copied again.
#[tokio::test(flavor = "multi_thread")]
async fn text_a_member_edited_gets_no_note_later() {
    let desk = Desk::new("slack-lost-own-words").await;
    let day = json!([
        message(0, "plain", vec![file(&desk, "F0N", "notes.txt", "expired")]),
        message(
            5,
            "untouched",
            vec![file(&desk, "F0M", "more.txt", "expired")]
        ),
    ]);
    let zip = export(&desk, day);
    desk.copy(&zip).await;
    for sql in [
        "UPDATE messages SET content = substr(content, 1, instr(content, char(10)) - 1)
          WHERE content LIKE '%could not be copied from Slack_'",
        "UPDATE imported_message_extras SET body = json_remove(body, '$.lost_files')",
    ] {
        sqlx::query(sql).execute(&desk.pool).await.unwrap();
    }
    let token = claims_ben(&desk).await;
    let (id, channel): (uuid::Uuid, uuid::Uuid) =
        sqlx::query_as("SELECT id, channel_id FROM messages WHERE content = 'plain'")
            .fetch_one(&desk.pool)
            .await
            .unwrap();
    let path = format!("/channels/{channel}/messages/{id}");
    let words = json!({ "content": "my own words" });
    let (status, answer) = desk.ask_as(&token, ("PATCH", &path), words).await;
    assert!(status.is_success(), "{status} {answer}");
    desk.copy(&zip).await;
    assert_eq!(
        last(&desk, 2).await,
        [
            "my own words",
            "untouched\n_more.txt could not be copied from Slack_"
        ]
    );
}
