// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every way a message goes. Each time it is pinned and in a thread, with one bare copy pinned in
//! another thread and one copy that has words of its own.

use serde_json::{Value, json};
use slimm_server::hub::{Event, MessageEvent};
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::media::Media;

use super::{Ways, id_of, message, moderator, thread_in, ways};

struct Going {
    all: Ways,
    message: MessageId,
    copy: MessageId,
    copies: ChannelId,
}

async fn going(name: &str) -> Going {
    let mut all = ways(name).await;
    let path = format!("/channels/{}/messages", all.thread);
    let original = all.post(&path, message("to be removed")).await;
    let copies = thread_in(&all.w, all.general).await;
    let forward = |note: &str| {
        let mut body = message(note);
        body["forwarded_from_id"] = original["id"].clone();
        body
    };
    let path = format!("/channels/{copies}/messages");
    let copy = id_of(&all.post(&path, forward("")).await);
    all.post(&path, forward("my own words")).await;
    let original = id_of(&original);
    for (channel, id) in [(all.thread, original), (copies, copy)] {
        let pinned = all.w.store.pin_message(channel, id, all.w.user.id).await;
        pinned.unwrap();
    }
    all.told();
    Going {
        all,
        message: original,
        copy,
        copies,
    }
}

impl Going {
    /// What clients are told whichever way a message goes: the copy that stays has lost what it
    /// forwarded, both that go are unpinned, and both threads count again when all are gone.
    fn check(&mut self, deleted: [&str; 2]) {
        let mut told = self.all.told();
        let last = told.last().expect("something is told");
        assert!(last.starts_with("count"), "counted too early: {told:?}");
        told.sort();
        let mut expected = vec!["edited", "unpinned", "unpinned", "count 0", "count 1"];
        expected.extend(deleted);
        expected.sort_unstable();
        assert_eq!(told, expected);
    }

    async fn blamed(&mut self) -> i64 {
        let sql = "SELECT COUNT(*) FROM moderation_audit_log WHERE action = 'messages_deleted'";
        self.all.number(sql).await
    }

    async fn all_gone(&self) {
        for id in [self.message, self.copy] {
            assert!(self.all.w.store.message(id).await.unwrap().is_none());
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn its_author_deletes_it() {
    let mut going = going("slimm-ways-delete").await;
    let path = format!("/channels/{}/messages/{}", going.all.thread, going.message);
    for is_first in [true, false] {
        let (status, _) = going.all.w.call_json("DELETE", &path, Value::Null).await;
        assert_eq!(status, 204);
        match is_first {
            true => going.check(["deleted", "deleted"]),
            false => assert!(going.all.told().is_empty(), "a second time tells nobody"),
        }
    }
    assert_eq!(going.blamed().await, 0);
    going.all_gone().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_moderator_deletes_it() {
    let mut going = going("slimm-ways-moderator").await;
    let (_, token) = moderator(&going.all.w).await;
    going.all.told();
    let path = format!("/channels/{}/messages/{}", going.all.thread, going.message);
    let to = ("DELETE", path.as_str());
    let (status, _) = going.all.w.call_json_as(&token, to, Value::Null).await;
    assert_eq!(status, 204);
    going.check(["deleted", "deleted"]);
    assert_eq!(going.blamed().await, 1);
    going.all_gone().await;
}

/// The batch is named on its own messages only, so that a client can fold them into one line.
#[tokio::test(flavor = "multi_thread")]
async fn a_moderator_deletes_several() {
    let mut going = going("slimm-ways-bulk").await;
    let (_, token) = moderator(&going.all.w).await;
    let path = format!("/channels/{}/messages", going.all.thread);
    let second = going.all.post(&path, message("as well")).await;
    going.all.told();
    let body = json!({ "message_ids": [going.message.to_string(), second["id"]] });
    let path = format!("{path}/bulk-delete");
    let to = ("POST", path.as_str());
    let (status, _) = going.all.w.call_json_as(&token, to, body).await;
    assert_eq!(status, 204);
    let mut told = going.all.told();
    told.sort();
    let expected = [
        "count 0",
        "count 1",
        "deleted",
        "deleted, one of 2",
        "deleted, one of 2",
        "edited",
        "unpinned",
        "unpinned",
    ];
    assert_eq!(told, expected);
    assert_eq!(going.blamed().await, 1);
    going.all_gone().await;
}

/// Its thread's own first message is younger here, so that the thread stays to be counted.
#[tokio::test(flavor = "multi_thread")]
async fn it_grows_too_old() {
    let mut going = going("slimm-ways-retention").await;
    let store = going.all.w.store.clone();
    store.set_message_retention_days(1).await.unwrap();
    sqlx::query("UPDATE messages SET created_at = 1000 WHERE id = ?")
        .bind(going.message)
        .execute(&mut going.all.db)
        .await
        .unwrap();
    let hub = going.all.w.hub.clone();
    slimm_server::run_message_retention_sweep_pass(&store, &Media::for_tests(), &hub).await;
    going.check(["deleted", "deleted"]);
    assert_eq!(going.blamed().await, 0);
    going.all_gone().await;
    let left = store.list_messages(going.copies, None, 10).await.unwrap();
    assert_eq!(left.len(), 1, "the copy with words of its own stays");
}

/// A client that gets a number out of turn asks for the whole stretch again.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_and_its_copies_go_in_the_order_of_their_numbers() {
    let mut all = ways("slimm-ways-order").await;
    let path = format!("/channels/{}/messages", all.general);
    let original = all.post(&path, message("to be removed")).await;
    for note in ["", "my own words", ""] {
        let mut forward = message(note);
        forward["forwarded_from_id"] = original["id"].clone();
        all.post(&path, forward).await;
    }
    all.told();
    let path = format!("{path}/{}", original["id"].as_str().unwrap());
    let (status, _) = all.w.call_json("DELETE", &path, Value::Null).await;
    assert_eq!(status, 204);
    let numbers: Vec<i64> = std::iter::from_fn(|| all.events.try_recv().ok())
        .filter_map(|event| match event {
            Event::Message(MessageEvent::Deleted { op_seq, .. }) => op_seq,
            Event::Message(MessageEvent::Edited { op_seq, .. }) => Some(op_seq),
            _ => None,
        })
        .collect();
    assert_eq!(numbers, [1, 2, 3, 4]);
}
