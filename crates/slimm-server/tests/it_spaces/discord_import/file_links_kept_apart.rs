// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Linked files where something is in their way: no room, an address that is not theirs, a
//! Discord that renews nothing, and forwards made here.

use axum::http::StatusCode;
use serde_json::json;
use slimm_discord::ids::Kind;
use slimm_fake_discord::cdn::{gif_embed, signed};
use slimm_server::discord::import::{Difference, Options};
use uuid::Uuid;

use super::api::{ask, owner};
use super::file_links::{assert_held, channel, held, lists_asked, old, say, upload_and_link};
use super::gifs::bare_side;
use super::world::{Side, about};

const MIB: usize = 1024 * 1024;

fn that_fit() -> Options {
    Options {
        files_that_fit: true,
        ..Options::default()
    }
}

async fn side_with_room(prefix: &str, room: usize) -> Side {
    let mut side = bare_side(prefix).await;
    side.state.media = side
        .state
        .media
        .clone()
        .with_total_ceiling(Some(room as u64));
    side
}

fn left_out(report: &[Difference]) -> i64 {
    let of = report.iter().filter(|d| d.kind == "files_left_out");
    of.map(|d| d.count).sum()
}

async fn stored(side: &Side) -> usize {
    let bytes = "SELECT COALESCE(SUM(size), 0) FROM attachments";
    side.count(bytes).await as usize
}

#[tokio::test(flavor = "multi_thread")]
async fn linked_files_larger_than_expected_do_not_stop_a_copy_of_what_fits() {
    let side = side_with_room("import-links-heavy", 40 * MIB).await;
    let mut said = Vec::new();
    for id in 71..81 {
        said.push(say(&side, &old(&side, (id, &format!("f-{id}.txt")))));
        side.fake
            .faults()
            .change(|plan| _ = plan.sizes.insert(id, 10 * MIB));
    }
    // One whose size Discord says, and that is older than all of them.
    let small = signed(&side.base, "attachments/999/60/small.txt");
    let small = json!({ "id": "60", "filename": "small.txt", "size": 400, "url": small });
    side.fake.change(said[0], json!({ "attachments": [small] }));
    let report = side.copy(that_fit()).await;
    let mut here = 0;
    for message in &said {
        here += held(&side, *message).await.1.len();
    }
    let stored = stored(&side).await;
    assert!((3..=4).contains(&here), "{here} files");
    assert_eq!(left_out(&report) as usize, 11 - here, "{report:?}");
    assert!(stored <= 36 * MIB, "room to go on sending files: {stored}");
    assert!(about(&report, "file_missing").is_empty(), "{report:?}");
    let again = side.copy(that_fit()).await;
    assert_eq!(left_out(&again) as usize, 11 - here, "{again:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn large_gifs_do_not_stop_a_copy_of_what_fits() {
    let side = side_with_room("import-gifs-heavy", 20 * MIB).await;
    for id in 1001..1006_u64 {
        let (page, video) = (format!("https://klipy.com/gifs/g-{id}"), id.to_string());
        let message = say(&side, &page);
        let embed = gif_embed(&side.base, &page, (&video, &video));
        side.fake.change(message, json!({ "embeds": [embed] }));
        side.fake
            .faults()
            .change(|plan| _ = plan.sizes.insert(id, 8 * MIB));
    }
    let report = side.copy(that_fit()).await;
    assert_eq!(left_out(&report), 3, "{report:?}");
    let gifs = "SELECT COUNT(*) FROM message_attachments WHERE gif_link IS NOT NULL";
    assert_eq!(side.count(gifs).await, 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_made_up_link_brings_no_file_of_another_channel() {
    for (prefix, options) in [
        ("import-links-made-up", Options::default()),
        ("import-links-made-up-fit", that_fit()),
    ] {
        let side = bare_side(prefix).await;
        let (upload, link) = upload_and_link(&side);
        side.fake
            .faults()
            .change(|plan| _ = plan.odd_addresses.insert(77));
        // The right number, and neither the channel nor the name it has there.
        let made_up = old(&side, (77, "x.txt")).replace("/999/", "/1/");
        let guess = say(&side, &made_up);
        side.copy(options).await;
        assert_held(&side, upload, "the plan", &["plan.txt"]).await;
        assert_held(&side, link, "", &["plan.txt"]).await;
        let (said, files) = held(&side, guess).await;
        assert!(said.starts_with(&made_up), "{said}");
        assert_eq!(files, Vec::<String>::new(), "{prefix}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_discord_that_fails_to_renew_addresses_stops_nothing() {
    let side = bare_side("import-links-no-renewal").await;
    side.fake
        .faults()
        .change(|plan| plan.fresh_addresses_fail = 401);
    let link = old(&side, (71, "cat.png"));
    let waits = say(&side, &link);
    let good = signed(&side.base, "attachments/999/72/dog.png");
    let works = say(&side, &good);
    let report = side.copy(Options::default()).await;
    assert_held(&side, works, "", &["dog.png"]).await;
    assert_held(&side, waits, &link, &[]).await;
    assert_eq!(lists_asked(&side), 1, "asked once and then left alone");
    let missing: Vec<_> = report.iter().filter(|d| d.kind == "file_missing").collect();
    assert_eq!(missing.len(), 1, "{report:?}");
    assert!(missing[0].detail.contains("ran out"), "{report:?}");
    side.fake
        .faults()
        .change(|plan| plan.fresh_addresses_fail = 0);
    side.copy(Options::default()).await;
    assert_held(&side, waits, "", &["cat.png"]).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_linked_file_is_called_what_it_was_called() {
    let side = bare_side("import-links-names").await;
    let link = say(&side, &old(&side, (74, "engine%20-%20d%C3%A9mo.txt")));
    side.copy(Options::default()).await;
    assert_held(&side, link, "", &["engine - d\u{e9}mo.txt"]).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_forward_made_here_gets_the_file_with_its_original() {
    let side = bare_side("import-links-passed-on").await;
    let link = old(&side, (71, "cat.png"));
    let original = say(&side, &link);
    side.fake
        .faults()
        .change(|plan| plan.no_fresh_addresses = true);
    side.copy(Options::default()).await;
    side.with_keeper().await;
    let token = owner(&side).await;
    let here = side.id(Kind::Channel, channel(&side)).await;
    let path = format!("/channels/{here}/messages");
    let body = json!({
        "id": Uuid::now_v7(), "content": "",
        "forwarded_from_id": side.id(Kind::Message, original).await,
    });
    let (status, sent) = ask(&side, &token, ("POST", &path), body).await;
    assert!(status.is_success(), "{status} {sent}");
    assert_eq!(sent["forwarded"]["content"], link);

    side.fake
        .faults()
        .change(|plan| plan.no_fresh_addresses = false);
    side.copy(Options::default()).await;
    assert_held(&side, original, "", &["cat.png"]).await;
    let path = format!("{path}/{}", sent["id"].as_str().unwrap());
    let (status, now) = ask(&side, &token, ("GET", &path), json!(null)).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(now["forwarded"]["content"], "", "{now}");
    assert_eq!(now["attachments"][0]["filename"], "cat.png", "{now}");
}
