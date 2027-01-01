// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of a copied server that come after its messages, and a file store that does not always
//! answer.

use std::collections::{HashMap, HashSet};
use std::time::Duration;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::seed::snowflake;
use slimm_server::discord::import::{Options, mend_emoji, mend_expressions};
use slimm_server::ids::EmojiId;

use super::api::ask;
use super::elsewhere::{Copied, STILL};
use super::expressions::{
    as_before, found, names, number, only_pictures, small, stickers_and_sounds,
};
use super::removal::removed;
use super::world::{Side, about};

/// An emoji of the server itself.
fn own(side: &Side) -> u64 {
    side.fake.world().emoji[3]
}

/// Says and reacts with an emoji of the server and one of another.
fn with_both(own: u64) -> Value {
    json!({
        "content": format!("ours <:Party_3:{own}> theirs <:Party_0:{STILL}>"),
        "reactions": [
            { "emoji": { "id": own.to_string(), "name": "Party_3" }, "count": 5 },
            { "emoji": { "id": STILL.to_string(), "name": "Party_0" }, "count": 7 },
        ],
    })
}

/// How a version from before left it: `own` was never here, and nothing is known of any other.
async fn never_had(it: &Copied, own: u64, message: u64) {
    as_before(&it.side, &[own]).await;
    it.as_before(&[(message, "ours :Party_3: theirs :Party_0:")])
        .await;
    let id = it.side.id(Kind::Emoji, own).await;
    sqlx::query("DELETE FROM imported_reactions WHERE emoji = ?")
        .bind(id.to_string())
        .execute(&it.side.pool)
        .await
        .unwrap();
    assert_eq!(it.reactions(message).await, [], "the control");
}

async fn all_are_due(side: &Side) {
    for sql in [
        "UPDATE copied_expressions SET next_try_at = 0",
        "UPDATE copied_emoji SET next_try_at = 0",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_emoji_brings_its_reactions_whatever_becomes_of_the_others() {
    let (it, _) = Copied::before("late-others", &[]).await;
    let own = own(&it.side);
    let message = it.side.fake.say(it.channel, 3, "");
    it.side.fake.change(message, with_both(own));
    it.side.copy(Options::default()).await;
    never_had(&it, own, message).await;
    // It is here before anybody asked for the other one, which then fails for a while.
    mend_expressions(&it.side.state).await.unwrap();
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.fails_first = HashMap::from([(STILL, 1000)]));
    mend_emoji(&it.side.state).await.unwrap();
    let ours = (":party_3:".to_owned(), 5);
    assert!(it.reactions(message).await.contains(&ours));
    faults.change(|plan| plan.fails_first.clear());
    all_are_due(&it.side).await;
    mend_emoji(&it.side.state).await.unwrap();
    let theirs = it.name(STILL).await;
    let all = [ours, (theirs.clone(), 7)];
    assert_eq!(it.reactions(message).await, all);
    let text = format!("ours :party_3: theirs {theirs}");
    assert_eq!(it.text(message).await, text);
}

#[tokio::test(flavor = "multi_thread")]
async fn one_that_comes_late_is_the_same_emoji_as_in_the_messages() {
    let (it, _) = Copied::before("late-one-emoji", &[]).await;
    let (side, own) = (&it.side, own(&it.side));
    let messages: Vec<u64> = (0..3).map(|_| side.fake.say(it.channel, 3, "")).collect();
    for message in &messages {
        side.fake.change(*message, with_both(own));
    }
    let faults = side.fake.faults();
    faults.change(|plan| plan.gone_pictures = HashSet::from([own]));
    side.copy(Options::default()).await;
    let lone = it.name(own).await;
    assert_eq!(it.reactions(messages[0]).await[0], (lone.clone(), 5));
    // Somebody joined it, and a moderator took it from another message.
    let (joined, cleared) = (it.here(messages[1]).await, it.here(messages[2]).await);
    let path = format!("/messages/{joined}/reactions/{lone}");
    let (status, _) = ask(side, &it.token, ("PUT", &path), Value::Null).await;
    assert!(status.is_success());
    sqlx::query("DELETE FROM imported_reactions WHERE message_id = ? AND emoji = ?")
        .bind(cleared)
        .bind(&lone)
        .execute(&side.pool)
        .await
        .unwrap();

    faults.change(|plan| plan.gone_pictures.clear());
    all_are_due(side).await;
    mend_expressions(&side.state).await.unwrap();
    let theirs = it.name(STILL).await;
    let ours = |count| (":party_3:".to_owned(), count);
    let other = (theirs.clone(), 7);
    assert_eq!(it.reactions(messages[0]).await, [ours(5), other.clone()]);
    assert_eq!(it.reactions(messages[1]).await, [ours(6), other.clone()]);
    assert_eq!(it.reactions(messages[2]).await, [other]);
    let text = format!("ours :party_3: theirs {theirs}");
    assert_eq!(it.text(messages[0]).await, text);
    let left = "SELECT COUNT(*) FROM copied_emoji WHERE sent_name = 'Party_3'";
    assert_eq!(side.count(left).await, 0);

    // Whoever joins now adds to the same number.
    let path = format!(
        "/messages/{}/reactions/:party_3:",
        it.here(messages[0]).await
    );
    let (status, _) = ask(side, &it.token, ("PUT", &path), Value::Null).await;
    assert!(status.is_success());
    assert_eq!(it.reactions(messages[0]).await[0], ours(6));
    mend_expressions(&side.state).await.unwrap();
    mend_emoji(&side.state).await.unwrap();
    assert_eq!(it.reactions(messages[0]).await[0], ours(6));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removed_server_stays_out_while_its_emoji_are_on_their_way() {
    let side = Side::new("late-removed", small()).await;
    stickers_and_sounds(&side);
    side.copy(only_pictures()).await;
    let emoji = side.fake.world().emoji.clone();
    as_before(&side, &emoji[3..20]).await;
    let faults = side.fake.faults();
    let asked = faults.pictures_asked().len();
    faults.change(|plan| plan.holds_pictures = true);
    let state = side.state.clone();
    let look = tokio::spawn(async move { mend_expressions(&state).await });
    while faults.pictures_asked().len() == asked {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    let name = side.status().await.guild.unwrap().1;
    side.imports()
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    removed(&side).await;
    // One of those on their way fails, too.
    faults.change(|plan| {
        plan.fails_first = HashMap::from([(emoji[19], 1000)]);
        plan.holds_pictures = false;
    });
    look.await.unwrap().unwrap();
    assert_eq!(names(&side).await, Vec::<String>::new());
    let left = "SELECT COUNT(*) FROM copied_expressions";
    assert_eq!(side.count(left).await, 0);
}

fn emoji(id: u64, name: &str, animated: bool) -> Value {
    json!({ "id": id.to_string(), "name": name, "animated": animated, "available": true, "roles": [] })
}

#[tokio::test(flavor = "multi_thread")]
async fn an_address_that_always_fails_does_not_lose_what_another_has() {
    let side = Side::new("late-broken", small()).await;
    let all: Vec<u64> = (0..10).map(number).collect();
    let sent = all.iter().map(|id| emoji(*id, &format!("spin{id}"), true));
    side.fake.set_guild("emojis", sent.collect());
    stickers_and_sounds(&side);
    // The last one was uploaded as WebP, so all but a still picture of it fails.
    side.fake.faults().change(|plan| {
        plan.broken_webp = all.iter().copied().collect();
        plan.no_gif = HashSet::from([all[9]]);
    });
    let report = side.copy(only_pictures()).await;
    let last = format!("spin{}", all[9]);
    assert_eq!(about(&report, "emoji_left_out"), [last.as_str()]);
    let mut looks = 0;
    let here = loop {
        let here = side.state.store.list_custom_emoji().await.unwrap();
        if let Some(late) = here.iter().find(|emoji| emoji.name == last) {
            assert!(!late.animated);
            break here;
        }
        looks += 1;
        assert!(looks < 14, "given up");
        all_are_due(&side).await;
        mend_expressions(&side.state).await.unwrap();
    };
    assert!(looks > 1, "a short fault must not make it a still for good");
    let moving = here.iter().filter(|e| e.name.starts_with("spin"));
    assert_eq!(moving.filter(|e| e.animated).count(), 9);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_short_rest_holds_up_a_look_for_no_longer_than_it_takes() {
    let side = Side::new("late-rests", small()).await;
    stickers_and_sounds(&side);
    side.copy(only_pictures()).await;
    let all = names(&side).await;
    let emoji = side.fake.world().emoji.clone();
    as_before(&side, &emoji[3..]).await;
    side.fake
        .faults()
        .change(|plan| plan.picture_rests_every = 15);
    let began = std::time::Instant::now();
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(names(&side).await, all);
    assert!(began.elapsed() >= Duration::from_secs(2), "it did not rest");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sound_gets_its_emoji_when_that_comes() {
    let side = Side::new("late-sound-emoji", small()).await;
    stickers_and_sounds(&side);
    let horn = side.fake.world().emoji[0];
    let faults = side.fake.faults();
    faults.change(|plan| plan.fails_first = HashMap::from([(horn, 1000)]));
    side.copy(only_pictures()).await;
    let shown = async || {
        let clips = side.state.store.list_sound_clips().await.unwrap();
        clips.into_iter().find(|c| c.name == "Quack").unwrap().emoji
    };
    assert_eq!(shown().await, None);
    faults.change(|plan| plan.fails_first.clear());
    all_are_due(&side).await;
    mend_expressions(&side.state).await.unwrap();
    let horn = side.id(Kind::Emoji, horn).await;
    assert_eq!(shown().await, Some(horn.to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn one_that_somebody_added_by_hand_is_not_added_again() {
    let (it, _) = Copied::before("late-by-hand", &[]).await;
    let (side, id) = (&it.side, number(1));
    side.fake
        .set_guild("emojis", json!([emoji(id, "Wave_Hi", false)]));
    let message = side.fake.say(it.channel, 3, "");
    side.fake.change(
        message,
        json!({ "content": format!("<:Wave_Hi:{id}>"),
                "reactions": [{ "emoji": { "id": id.to_string(), "name": "Wave_Hi" }, "count": 4 }] }),
    );
    let picture = crate::support::images::png(9, 9, &[]);
    side.fake
        .faults()
        .change(|plan| plan.odd_pictures = HashMap::from([(id, picture.clone())]));
    let (store, media) = (&side.state.store, &side.state.media);
    let own = slimm_server::emoji::add_emoji(store, media, "wave_hi", picture, Some(side.admin))
        .await
        .unwrap();
    let report = side.copy(only_pictures()).await;
    assert_eq!(
        names(side)
            .await
            .iter()
            .filter(|n| n.starts_with("wave_hi"))
            .count(),
        1
    );
    assert_eq!(found(&report, "emoji_copied")[0].2, 1);
    assert!(about(&report, "emoji_renamed").is_empty(), "{report:?}");
    assert_eq!(it.text(message).await, ":wave_hi:");
    assert_eq!(it.reactions(message).await, [(":wave_hi:".to_owned(), 4)]);

    // It is that person's, so it does not go with the server.
    let name = side.status().await.guild.unwrap().1;
    side.imports()
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    removed(side).await;
    let left = store.list_custom_emoji().await.unwrap();
    let left: Vec<&str> = left.iter().map(|e| e.id.as_str()).collect();
    assert_eq!(left, [own.id.as_str()]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_raised_limit_and_names_that_were_lost_are_in_the_report() {
    let side = Side::new("late-told", small()).await;
    let named = |n: u64, name: &str| json!({ "id": snowflake(1_600_000_000_000 + n, n).to_string(), "name": name, "format_type": 1, "tags": "" });
    side.fake.set_guild(
        "stickers",
        json!([
            named(
                1,
                "\u{41a}\u{43e}\u{442} \u{43c}\u{430}\u{448}\u{435}\u{442}"
            ),
            named(2, "\u{41e}\u{439} hey"),
            named(3, "Wavy cat!"),
            named(4, "wavy CAT"),
        ]),
    );
    let store = &side.state.store;
    store.set_custom_emoji_limit(20).await.unwrap();
    let report = side.copy(only_pictures()).await;
    let all = side.fake.world().emoji.len() as i64 + 4;
    assert_eq!(store.custom_emoji_limit().await.unwrap(), all);
    let raised = format!("from 20 to {all}");
    assert_eq!(
        found(&report, "emoji_limit_raised"),
        [("emoji", raised.as_str(), 1)]
    );
    let here = names(&side).await;
    for name in ["sticker", "hey", "wavy_cat", "wavy_cat_2"] {
        assert!(here.iter().any(|one| one == name), "{name} of {here:?}");
    }
    assert_eq!(
        found(&report, "sticker_renamed"),
        [
            ("wavy CAT", "wavy_cat_2", 1),
            (
                "\u{41a}\u{43e}\u{442} \u{43c}\u{430}\u{448}\u{435}\u{442}",
                "sticker",
                1
            ),
            ("\u{41e}\u{439} hey", "hey", 1),
        ]
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn one_removed_before_its_messages_had_it_stays_in_them_alone() {
    let (it, _) = Copied::before("late-taken-out", &[]).await;
    let (side, own) = (&it.side, own(&it.side));
    let message = side.fake.say(it.channel, 3, "");
    side.fake.change(message, with_both(own));
    side.copy(Options::default()).await;
    never_had(&it, own, message).await;
    // The message waits until the other emoji was asked for.
    mend_expressions(&side.state).await.unwrap();
    let id = EmojiId(side.id(Kind::Emoji, own).await);
    side.state.store.delete_custom_emoji(id).await.unwrap();
    mend_emoji(&side.state).await.unwrap();
    let (ours, theirs) = (it.name(own).await, it.name(STILL).await);
    let text = format!("ours {ours} theirs {theirs}");
    assert_eq!(it.text(message).await, text);
    assert_eq!(
        it.reactions(message).await,
        [(ours.clone(), 5), (theirs, 7)]
    );
    assert_eq!(it.picture(&ours).await, StatusCode::OK);
    mend_expressions(&side.state).await.unwrap();
    assert!(!names(side).await.iter().any(|name| name == "party_3"));
}
