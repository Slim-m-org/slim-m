// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the link once left out stays out, also when everything is compared again later: another
//! bridge's copies, and what was said while a direction was closed.

use serde_json::{Value, json};

use super::media::upload;
use super::rights::time_out_here;
use super::world::{Linked, small};

/// Says something there as another bridge does, through a webhook of its own.
fn bridge(link: &Linked, channel: u64, (text, files): (&str, Value)) -> u64 {
    let parts = json!({ "content": text, "attachments": files, "webhook_id": "77",
        "author": { "id": "77", "username": "some bridge", "bot": true, "avatar": null } });
    link.fake().post(channel, 7, parts)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_bridge_that_names_the_author_is_noticed_and_counted() {
    let mut link = Linked::new("link-bridge").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    link.say(&ann, general, "round and round").await;
    link.there(general, "round and round").await;
    let copies = [
        "**ann**: round and round",
        "<ann (slim-m)> round and round",
        "round and round",
    ];
    let mut copies: Vec<u64> = copies
        .iter()
        .map(|text| bridge(&link, general, (text, json!([]))))
        .collect();
    let news = bridge(&link, general, ("**ann**: something else", json!([])));
    link.until_words(link.copy_of(news).await, Some("**ann**: something else"))
        .await;
    // Who carries it round does not forget it because this process died.
    link.restart().await;
    link.until_live().await;
    copies.push(bridge(&link, general, ("[ann] round and round", json!([]))));
    link.heard(general).await;
    link.settled().await;
    assert_eq!(link.status().await.left_out, 4);
    link.compared_again().await;
    for id in copies {
        assert_eq!(link.words(link.copy_of(id).await).await, None);
    }
    // Looking at them again is not another copy.
    assert_eq!(link.status().await.left_out, 4);
}

/// A file without a word is a message as well.
#[tokio::test(flavor = "multi_thread")]
async fn a_bridge_that_brings_back_a_file_is_noticed() {
    let link = Linked::new("link-bridge-file").await;
    let general = link.channel("general");
    let ann = link.member("ann", None).await;
    let file = upload(&link, &ann, "cat.bin", vec![7; 900]).await;
    let here = link.here(general).await;
    link.say_in(&ann, here, json!({ "attachment_ids": [file["id"]] }))
        .await;
    link.there(general, "").await;
    let about = |name: &str, size: i64| {
        let id = link.fake().new_id();
        let path = format!("attachments/{general}/{id}/{name}");
        let url = slimm_fake_discord::cdn::signed(link.fake().base(), &path);
        json!([{ "id": id.to_string(), "filename": name, "size": size, "url": url }])
    };
    let copy = bridge(&link, general, ("", about("cat.bin", 900)));
    let named = bridge(&link, general, ("**ann**", about("cat.bin", 900)));
    let another = bridge(&link, general, ("", about("dog.bin", 901)));
    link.until_words(link.copy_of(another).await, Some(""))
        .await;
    for id in [copy, named] {
        assert_eq!(link.words(link.copy_of(id).await).await, None);
    }
    assert_eq!(link.status().await.left_out, 2);
}

/// Stretches that lie in each other. A number is only looked for in the last one before it.
pub const OVERLAPPING: &str =
    "SELECT COUNT(*) FROM discord_link_withheld a JOIN discord_link_withheld b
    ON b.channel_id = a.channel_id AND b.first > a.first AND b.first <= a.last";

/// Every reason to leave something out, and every way to find it again.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_that_was_left_out_is_found_later() {
    let mut link = Linked::copied("link-left-out", small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number)).await;
    link.begin().await;
    let general = link.channel("general");
    link.set_mode(general, "out").await;
    let off = link.fake().say(general, 5, "said while it was off");
    link.fake().say(link.channel("off-topic"), 5, "elsewhere");
    link.settled().await;
    link.set_mode(general, "both").await;
    link.show_there(general, false);
    let hidden = link.fake().say(general, 5, "said while it was hidden");
    link.show_there(general, true);
    link.heard(general).await;
    time_out_here(&link, ann.id.0).await;
    let silenced = link.fake().say(general, 6, "said while timed out");
    link.heard(general).await;
    sqlx::query("DELETE FROM member_timeouts")
        .execute(&link.side.pool)
        .await
        .unwrap();

    // The slow look, a gap, and a new process that goes on with the old session.
    link.compared_again().await;
    link.restart().await;
    link.until_live().await;
    link.links().halt().await;
    link.fake().log().cut(true);
    link.restart().await;
    link.heard(general).await;
    link.settled().await;
    for id in [off, hidden, silenced] {
        assert_eq!(link.words(link.copy_of(id).await).await, None);
    }
    assert_eq!(link.side.count(OVERLAPPING).await, 0);
    // Its author may still take it back there, which is nothing here.
    link.fake().delete(general, off);
    link.heard(general).await;
}
