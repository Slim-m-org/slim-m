// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is told of the emoji of other servers in copied messages, and a copy that does not know of
//! them yet.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_server::discord::import::{Check, Options};
use slimm_server::ids::{ChannelId, RoleId};
use slimm_server::permissions::Permissions;

use super::api::ask;
use super::elsewhere::{Copied, GONE, STILL, says, words};

const HIDDEN: u64 = 900_000_000_000_000_006;
const IN_THREAD: u64 = 900_000_000_000_000_007;

#[tokio::test(flavor = "multi_thread")]
async fn reactions_that_came_during_a_copy_outlive_its_second_reading() {
    let (it, _) = Copied::before("elsewhere-during", &[]).await;
    let side = &it.side;
    let general = &side.fake.world().channels[6];
    // Read in the first page, but old: Discord's counts of the last minutes are not compared.
    let old = side.expected(general).into_iter().rev().nth(20).unwrap();
    let mut reacted = words()[0].clone();
    reacted["type"] = json!(0);
    side.fake.change(old, reacted.clone());
    side.begin_agreed().await;
    side.fake.faults().change(|plan| {
        plan.latency_ms = 100;
        plan.miscounts_by = 3;
    });
    side.start(Options {
        check: Check::Counts,
        ..Options::default()
    })
    .await;
    let id = it.here(old).await;
    let is_here = async || {
        let found = sqlx::query_scalar("SELECT COUNT(*) FROM messages WHERE id = ?").bind(id);
        let found: i64 = found.fetch_one(&side.pool).await.unwrap();
        found == 1
    };
    while !is_here().await {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    // It is read again only once its channel was counted.
    side.fake.faults().change(|plan| {
        plan.held_counts.insert(general.id);
        plan.latency_ms = 0;
    });
    it.mend().await;
    assert_eq!(it.reactions(old).await.len(), 3);

    // One more person reacted there before it is read again.
    reacted["reactions"][1]["count"] = json!(8);
    side.fake.change(old, reacted);
    side.fake.faults().change(|plan| plan.held_counts.clear());
    side.done().await;
    let again = "SELECT again FROM discord_channels WHERE snowflake = ?";
    let again: i64 = sqlx::query_scalar(again)
        .bind(general.id as i64)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert!(again > 0, "it was read a second time");
    let expected = [
        ("\u{1F44D}".to_owned(), 2),
        (it.name(STILL).await, 8),
        (it.name(GONE).await, 3),
    ];
    assert_eq!(it.reactions(old).await, expected);
}

async fn listed(it: &Copied, token: &str) -> Vec<String> {
    let (_, all) = ask(&it.side, token, ("GET", "/emoji"), Value::Null).await;
    let all = all.as_array().unwrap().iter();
    let names = all.filter_map(|one| Some(one["bot"]["name"].as_str()?.to_owned()));
    let mut names: Vec<String> = names.collect();
    names.sort();
    names
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_is_told_of_one_in_a_channel_they_may_not_see() {
    let said = [says(&format!("<:both:{STILL}> <:hidden:{HIDDEN}>"))];
    let (it, _) = Copied::before("elsewhere-hidden", &said).await;
    let side = &it.side;
    let thread = side.fake.open_thread(it.channel, None, "aside");
    side.fake
        .say(thread, 4, &format!("<:threaded:{IN_THREAD}>"));
    let open = side.fake.world().channels[7].id;
    assert_ne!(open, it.channel);
    side.fake.say(open, 4, &format!("<:both:{STILL}>"));
    side.copy(Options::default()).await;

    let store = &side.state.store;
    let member = store.create_user("member", "Member").await.unwrap().id;
    let member = store.open_session(member, "cli").await.unwrap();
    let member = member.access_token;
    let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1");
    let everyone = RoleId(everyone.fetch_one(&side.pool).await.unwrap());
    let see = async |channel: u64, is_seen: bool| {
        let channel = ChannelId(side.id(Kind::Channel, channel).await);
        let (view, none) = (Permissions::VIEW_CHANNEL, Permissions::NONE);
        let (allow, deny) = if is_seen { (view, none) } else { (none, view) };
        let set = store.set_role_overwrite(channel, everyone, allow, deny);
        set.await.unwrap();
    };
    see(open, true).await;
    see(it.channel, true).await;
    let all = ["both", "hidden", "threaded"];
    assert_eq!(listed(&it, &member).await, all);
    see(it.channel, false).await;
    assert_eq!(listed(&it, &member).await, ["both"]);
    assert_eq!(listed(&it, &it.token).await, all, "an administrator");

    // What is not said there any more is not listed either.
    let key = "DELETE FROM copied_emoji_uses WHERE snowflake = ?";
    sqlx::query(key)
        .bind(HIDDEN as i64)
        .execute(&side.pool)
        .await
        .unwrap();
    it.mend().await;
    assert_eq!(listed(&it, &it.token).await, ["both", "threaded"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_export_has_them_with_their_names_and_pictures() {
    let (it, _) = Copied::before("elsewhere-export", &words()).await;
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.gone_pictures = [GONE].into());
    it.side.copy(Options::default()).await;
    let store = &it.side.state.store;
    let mut rows = store.export_space_emoji();
    let mut emoji = Vec::new();
    while let Some(row) = rows.recv().await {
        let row = row.unwrap();
        if !row["copied_name"].is_null() {
            emoji.push(row);
        }
    }
    let mut rows = store.export_space_attachments();
    let mut files = Vec::new();
    while let Some(row) = rows.recv().await {
        files.push(row.unwrap()["sha256"].clone());
    }
    let counted = store.export_space_counts().await.unwrap().1;
    assert_eq!(counted, files.len() as i64);
    assert_eq!(emoji.len(), 3, "{emoji:?}");
    for (number, name) in [(STILL, "Party_0"), (GONE, "old_one")] {
        let stands = it.name(number).await;
        let one = emoji.iter().find(|one| one["copied_name"] == name);
        let one = one.unwrap_or_else(|| panic!("{name} in {emoji:?}"));
        assert_eq!(format!(":{}:", one["name"].as_str().unwrap()), stands);
        let has_picture = files.contains(&one["sha256"]);
        assert_eq!(has_picture, number == STILL, "{one}");
        assert_eq!(one["sha256"].is_null(), number == GONE, "{one}");
    }
}
