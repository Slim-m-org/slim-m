// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Nothing goes where more people read, and nobody writes there who could not.

use std::time::Duration;

use slimm_fake_discord::Overwrite;
use slimm_server::discord::import::{Imports, SourceConfig};
use slimm_server::discord::link::Links;

use super::world::{Linked, small, until};
use crate::discord_import::world::config;

const VIEW: u64 = 1 << 10;
const SEND: u64 = 1 << 11;

fn everyone(link: &Linked, allow: u64, deny: u64) -> Overwrite {
    Overwrite {
        target: link.fake().world().guild,
        is_person: false,
        allow,
        deny,
    }
}

async fn closed(link: &Linked, channel: u64) -> (Option<String>, Option<String>) {
    let id = link.here(channel).await;
    let all = link.status().await.channels.into_iter();
    let mut all = all.filter(|channel| channel.id.0 == id);
    let found = all.next().unwrap();
    (found.closed_in, found.closed_out)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_that_is_hidden_there_brings_nothing_more_here() {
    let link = Linked::new("link-hidden-there").await;
    let general = link.channel("general");
    assert_eq!(closed(&link, general).await, (None, None));
    let ann = link.member("ann", None).await;
    link.fake().set_rules(general, &[everyone(&link, 0, VIEW)]);
    link.fake().announce_channel(general);
    // Said right after: the rule came first, so it has to count.
    let secret = link.fake().say(general, 5, "a secret");
    until("the way in to close", async || {
        closed(&link, general).await.0
    })
    .await;
    link.say(&ann, general, "still open the other way").await;
    link.fake().set_rules(general, &[]);
    link.fake().announce_channel(general);
    let after = link.fake().say(general, 5, "open again");
    link.until_words(link.copy_of(after).await, Some("open again"))
        .await;
    assert_eq!(link.words(link.copy_of(secret).await).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_that_is_hidden_here_sends_nothing_there() {
    let link = Linked::new("link-hidden-here").await;
    let general = link.channel("general");
    let keeper = link.keeper().await;
    let here = link.here(general).await;
    let everyone: uuid::Uuid = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
        .fetch_one(&link.side.pool)
        .await
        .unwrap();
    let path = format!("/channels/{here}/overwrites/role/{everyone}");
    let body = serde_json::json!({ "allow": 0, "deny": VIEW_HERE });
    let (status, answer) = link.ask(&keeper, ("PUT", &path), body).await;
    assert!(status.is_success(), "{status} {answer}");
    link.say(&keeper, general, "between us").await;
    until("the way out to close", async || {
        closed(&link, general).await.1
    })
    .await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    link.settled().await;
    assert_eq!(link.new_there(general).len(), 0);
}

const HISTORY: u64 = 1 << 16;
const MENTION_EVERYONE: u64 = 1 << 17;
const VIEW_HERE: i64 = slimm_server::permissions::Permissions::VIEW_CHANNEL.bits();

#[tokio::test(flavor = "multi_thread")]
async fn whoever_may_not_write_there_does_not_through_the_link() {
    let link = Linked::new("link-mute").await;
    let general = link.channel("general");
    let (ann, keeper) = (link.member("ann", None).await, link.keeper().await);
    link.fake().set_rules(general, &[everyone(&link, 0, SEND)]);
    link.fake().announce_channel(general);
    let after = link.fake().say(general, 5, "quiet please");
    link.until_words(link.copy_of(after).await, Some("quiet please"))
        .await;
    link.say(&ann, general, "but I").await;
    link.say(&keeper, general, "thank you").await;
    link.there(general, "thank you").await;
    assert_eq!(link.new_there(general).len(), 2);
}

pub async fn time_out_here(link: &Linked, who: uuid::Uuid) {
    sqlx::query(
        "INSERT INTO member_timeouts (user_id, until, issued_at) VALUES (?, 9000000000000, 0)",
    )
    .bind(who)
    .execute(&link.side.pool)
    .await
    .unwrap();
}

/// Person 6 has an account on both sides.
#[tokio::test(flavor = "multi_thread")]
async fn a_timeout_there_holds_for_what_is_said_here() {
    let link = Linked::copied("link-timeout-there", small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number)).await;
    // It began while nobody listened, so no event tells of it.
    link.fake().set_timeout(number, 9_000_000_000_000);
    link.begin().await;
    let general = link.channel("general");
    link.say(&ann, general, "not allowed to").await;
    link.settled().await;
    assert_eq!(link.new_there(general).len(), 0);
    link.fake().set_timeout(number, 0);
    link.fake().announce_member(6);
    let after = link.fake().say(general, 5, "and on it goes");
    link.until_words(link.copy_of(after).await, Some("and on it goes"))
        .await;
    link.say(&ann, general, "allowed again").await;
    link.there(general, "allowed again").await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_timeout_or_ban_here_holds_for_what_is_said_there() {
    let link = Linked::copied("link-timeout-here", small()).await;
    let people = &link.fake().world().people;
    let ann = link.member("ann", Some(people.id(6))).await;
    let bob = link.member("bob", Some(people.id(7))).await;
    link.begin().await;
    let general = link.channel("general");
    time_out_here(&link, ann.id.0).await;
    sqlx::query("INSERT INTO space_removals (user_id, removed_at, may_return) VALUES (?, 0, 0)")
        .bind(bob.id)
        .execute(&link.side.pool)
        .await
        .unwrap();
    let silent = [6, 7].map(|who| link.fake().say(general, who, "not allowed to"));
    let after = link.fake().say(general, 5, "and on it goes");
    link.until_words(link.copy_of(after).await, Some("and on it goes"))
        .await;
    for said in silent {
        assert_eq!(link.words(link.copy_of(said).await).await, None);
    }
}

/// An administrator's word makes somebody that person here. On Discord it gives them nothing.
#[tokio::test(flavor = "multi_thread")]
async fn whoever_is_only_vouched_for_has_no_name_or_right_there() {
    let link = Linked::copied("link-vouched", small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", None).await;
    sqlx::query("INSERT INTO discord_vouched (snowflake, user_id, created_at) VALUES (?, ?, 0)")
        .bind(number as i64)
        .bind(ann.id)
        .execute(&link.side.pool)
        .await
        .unwrap();
    link.begin().await;
    let general = link.channel("general");
    link.say(&ann, general, "who am I").await;
    let there = link.there(general, "who am I").await;
    assert_eq!(there["author"]["username"], "ann (slim-m)");
    link.fake().set_timeout(number, 9_000_000_000_000);
    link.fake().announce_member(6);
    let said = link.fake().say(general, 6, "and there");
    link.until_words(link.copy_of(said).await, Some("and there"))
        .await;
    let author: Option<uuid::Uuid> =
        sqlx::query_scalar("SELECT author_id FROM messages WHERE id = ?")
            .bind(link.copy_of(said).await)
            .fetch_one(&link.side.pool)
            .await
            .unwrap();
    assert_eq!(author, Some(ann.id.0));
    link.say(&ann, general, "timed out there").await;
    link.settled().await;
    let there = link.new_there(general);
    assert!(there.iter().all(|m| m["content"] != "timed out there"));
}

/// New servers give everybody the right to ping everybody, and a copy takes it over.
#[tokio::test(flavor = "multi_thread")]
async fn only_a_proven_account_wakes_everybody_there() {
    let link = Linked::copied("link-ping", small()).await;
    link.fake()
        .set_everyone(VIEW | SEND | HISTORY | MENTION_EVERYONE);
    let here = slimm_server::permissions::Permissions::MENTION_EVERYONE.bits();
    sqlx::query("UPDATE roles SET permissions = permissions | ? WHERE is_everyone = 1")
        .bind(here)
        .execute(&link.side.pool)
        .await
        .unwrap();
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", None).await;
    let bob = link.member("bob", Some(number)).await;
    link.begin().await;
    let general = link.channel("general");
    for (who, text, wakes) in [
        (&ann, "@everyone from ann", false),
        (&bob, "@everyone from bob", true),
    ] {
        link.say(who, general, text).await;
        let there = link.there(general, text).await;
        assert_eq!(there["mention_everyone"], wakes, "{there}");
    }
}

/// A test on a real server must not wake the people in it, whatever they may do.
#[tokio::test(flavor = "multi_thread")]
async fn a_link_that_may_not_ping_wakes_nobody() {
    let mut link = Linked::copied("link-no-ping", small()).await;
    link.side.state.discord_links = Links::beside(&Imports::with(SourceConfig {
        may_ping: false,
        ..config(&link.side.base)
    }));
    link.fake()
        .set_everyone(VIEW | SEND | HISTORY | MENTION_EVERYONE);
    let here = slimm_server::permissions::Permissions::MENTION_EVERYONE.bits();
    sqlx::query("UPDATE roles SET permissions = permissions | ? WHERE is_everyone = 1")
        .bind(here)
        .execute(&link.side.pool)
        .await
        .unwrap();
    let number = link.fake().world().people.id(6);
    let bob = link.member("bob", Some(number)).await;
    link.begin().await;
    let general = link.channel("general");
    link.say(&bob, general, "@everyone from bob").await;
    let there = link.there(general, "@everyone from bob").await;
    assert_eq!(there["mention_everyone"], false, "{there}");
}

/// What a hidden channel or category is called there from now on is nobody's business here.
#[tokio::test(flavor = "multi_thread")]
async fn names_of_what_is_hidden_there_stay_there() {
    let link = Linked::new("link-hidden-names").await;
    let general = link.channel("general");
    let category = link.fake().add_channel(None, "plans", &[]);
    link.fake().announce_channel(category);
    let categories = "SELECT COUNT(*) FROM channel_categories WHERE name = ?";
    let has_category = async |name: &str| {
        let count = sqlx::query_scalar::<_, i64>(categories).bind(name);
        count.fetch_one(&link.side.pool).await.unwrap() > 0
    };
    until("the category", async || {
        has_category("plans").await.then_some(())
    })
    .await;
    for hidden in [general, category] {
        link.fake().set_rules(hidden, &[everyone(&link, 0, VIEW)]);
        link.fake().announce_channel(hidden);
    }
    until("the way in to close", async || {
        closed(&link, general).await.0
    })
    .await;

    let parts = serde_json::json!({ "name": "layoffs", "topic": "who has to go" });
    link.fake().change_place(general, &parts);
    link.fake().change_place(category, &parts);
    let first = link.fake().say(general, 5, "about may");
    let thread = link
        .fake()
        .open_thread(general, Some(first), "layoffs in may");
    link.fake().announce_channel(thread);
    link.fake().say(thread, 5, "layoffs, said in a thread");
    // Later than all of that, and in a channel that everybody reads.
    let other = link.fake().make_channel(0, "news", None);
    let last = link.fake().say(other, 5, "good morning");
    link.until_words(link.copy_of(last).await, Some("good morning"))
        .await;
    let known: Vec<String> = sqlx::query_scalar(
        "SELECT name || COALESCE(topic, '') FROM channels
         UNION ALL SELECT name FROM channel_categories
         UNION ALL SELECT content FROM messages",
    )
    .fetch_all(&link.side.pool)
    .await
    .unwrap();
    let told: Vec<_> = known
        .iter()
        .filter(|it| it.contains("layoffs") || it.contains("who has to go"))
        .collect();
    assert!(told.is_empty(), "{told:?}");

    // Open again, it is called here what it is called there.
    link.fake().set_rules(general, &[]);
    link.fake().announce_channel(general);
    until("the new name", async || {
        let id = link.here(general).await;
        let name = sqlx::query_scalar::<_, String>("SELECT name FROM channels WHERE id = ?");
        let name = name.bind(id).fetch_one(&link.side.pool).await.unwrap();
        (name == "layoffs").then_some(())
    })
    .await;
}
