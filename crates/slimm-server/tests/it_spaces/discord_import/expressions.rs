// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! All emoji, stickers and sounds of a server are here after a copy, whatever is odd about them.

use std::collections::{HashMap, HashSet};

use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_fake_discord::seed::snowflake;
use slimm_server::discord::import::{Difference, Options, mend_expressions};
use slimm_server::ids::{EmojiId, SoundClipId};
use uuid::Uuid;

use super::world::{Side, about};

const MADE: u64 = 1_600_000_000_000;
/// With 50 it is a server with as many emoji as Discord allows, and takes a minute.
const OF_EACH_KIND: u64 = 10;

/// Emoji of one awkward kind.
struct Odd {
    kind: &'static str,
    numbers: std::ops::Range<u64>,
}

impl Odd {
    fn ids(&self) -> HashSet<u64> {
        self.numbers.clone().map(number).collect()
    }
}

pub(super) fn number(n: u64) -> u64 {
    snowflake(MADE + n * 1000, n)
}

/// Four times as many ordinary ones.
fn kinds() -> Vec<Odd> {
    let kinds = [
        "ordinary", "ordinary", "ordinary", "ordinary", "webp", "avif", "gif", "case", "long",
        "standard",
    ];
    let numbers = (0..).step_by(50).map(|n| n..n + OF_EACH_KIND);
    let kinds = kinds.into_iter().zip(numbers);
    let kinds = kinds.map(|(kind, numbers)| Odd { kind, numbers });
    kinds.collect()
}

fn of(kinds: &[Odd], kind: &str) -> HashSet<u64> {
    let some = kinds.iter().filter(|odd| odd.kind == kind);
    some.flat_map(Odd::ids).collect()
}

fn named(kind: &str, n: u64) -> String {
    match kind {
        "case" => {
            ["Wow", "wow", "WOW", "woW", "wOw"][(n % 5) as usize].to_owned() + &(n / 5).to_string()
        }
        // Thirty-two letters that differ in one capital.
        "long" => {
            let (at, half) = ((n % 25) as usize, n % 50 / 25);
            let mut name = "abcdefghijklmnopqrstuvwxyz_12345".to_owned();
            if half == 0 {
                let upper = name[at..=at].to_ascii_uppercase();
                name.replace_range(at..=at, &upper);
            } else {
                name.replace_range(31..32, &(at % 10).to_string());
                name.replace_range(30..31, &(at / 10).to_string());
            }
            name
        }
        "standard" => ["smile", "heart", "fire", "tada", "wave"][(n % 5) as usize].to_owned(),
        _ => format!("Party_{n}"),
    }
}

/// A server of many emoji. Some of the ordinary ones belong to a role or an integration,
/// cannot be used at the moment, or have a picture that is too large, too wide or slow to come.
fn awkward(side: &Side) -> Vec<(u64, String, &'static str)> {
    let mut all = Vec::new();
    let mut sent = Vec::new();
    for odd in kinds() {
        for n in odd.numbers.clone() {
            let (id, name) = (number(n), named(odd.kind, n));
            sent.push(json!({
                "id": id.to_string(), "name": name, "require_colons": true,
                "animated": matches!(odd.kind, "gif" | "webp" | "avif"),
                "managed": n == 1, "available": n != 2,
                "roles": if n == 3 { json!(["77"]) } else { json!([]) },
            }));
            all.push((id, name, odd.kind));
        }
    }
    side.fake.set_guild("emojis", Value::Array(sent));
    let kinds = kinds();
    side.fake.faults().change(|plan| {
        plan.no_gif = of(&kinds, "webp");
        plan.no_gif.extend(of(&kinds, "avif"));
        plan.big_pictures = HashSet::from([number(4), number(304)]);
        plan.odd_pictures = HashMap::from([(number(5), wide())]);
        plan.fails_first = HashMap::from([(number(6), 1), (number(7), 2)]);
        plan.gone_pictures = HashSet::from([number(8)]);
    });
    all
}

/// Wider than an emoji may be.
fn wide() -> Vec<u8> {
    crate::support::images::png(2000, 40, &[])
}

pub(super) fn only_pictures() -> Options {
    Options {
        files: false,
        avatars: false,
        ..Options::default()
    }
}

pub(super) fn small() -> Spec {
    Spec {
        messages: 60,
        people: 10,
        ..Spec::default()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn every_emoji_comes_whatever_is_odd_about_it() {
    let side = Side::new("expressions-all", small()).await;
    let picture = crate::support::images::png(8, 8, &[]);
    let (store, media) = (&side.state.store, &side.state.media);
    slimm_server::emoji::add_emoji(store, media, "party_9", picture, None)
        .await
        .unwrap();
    let sent = awkward(&side);
    let report = side.copy(only_pictures()).await;
    let here = store.list_custom_emoji().await.unwrap();
    let here: HashMap<&str, &str> = here
        .iter()
        .map(|e| (e.id.as_str(), e.name.as_str()))
        .collect();
    let mut lost: Vec<(&str, &str)> = Vec::new();
    for (id, name, kind) in &sent {
        let id = side.id(Kind::Emoji, *id).await.to_string();
        if !here.contains_key(id.as_str()) {
            lost.push((kind, name));
        }
    }
    let why: Vec<_> = report
        .iter()
        .filter(|d| d.kind == "emoji_left_out")
        .collect();
    let mut by_kind: HashMap<&str, usize> = HashMap::new();
    for (kind, _) in &lost {
        *by_kind.entry(kind).or_default() += 1;
    }
    assert_eq!(lost, [("ordinary", "Party_8")], "{by_kind:?} {why:#?}");
    assert_eq!(about(&report, "emoji_left_out"), ["Party_8"]);
}

const FORMATS: [(&str, u64); 4] = [
    ("Wavy Cat!", 1),
    ("wavy cat", 2),
    ("Dance", 4),
    ("Drawn", 3),
];

fn sticker(n: usize) -> u64 {
    number(1000 + n as u64)
}

fn sound(n: u64) -> u64 {
    number(2000 + n)
}

/// One sticker of every kind, and sounds that each have something odd.
pub(super) fn stickers_and_sounds(side: &Side) {
    let stickers = FORMATS.iter().enumerate().map(|(n, (name, format))| {
        json!({ "id": sticker(n).to_string(), "name": name, "format_type": format, "tags": "wave" })
    });
    side.fake.set_guild("stickers", stickers.collect());
    let emoji = side.fake.world().emoji[0].to_string();
    let named = |n: u64, name: &str, volume: f64| json!({ "sound_id": sound(n).to_string(), "name": name, "volume": volume });
    let mut sounds = [
        named(0, "Quack", 0.5),
        named(1, "quack", 1.0),
        named(2, "so\u{200b}ft", 0.0),
        named(3, "far too long", 1.0),
        named(4, "no sound at all", 1.0),
        named(5, "as ogg", 1.0),
        named(6, "gone", 1.0),
    ];
    sounds[0]["emoji_id"] = json!(emoji);
    sounds[1]["emoji_name"] = json!("\u{1f986}");
    side.fake
        .set_guild("soundboard-sounds", json!({ "items": sounds }));
    side.fake.faults().change(|plan| {
        plan.odd_pictures = HashMap::from([
            (sticker(1), moving_png()),
            (sound(1), mp3(200)),
            (sound(3), mp3(300)),
            (sound(4), b"no sound".to_vec()),
            (sound(5), ogg()),
        ]);
        plan.gone_pictures = HashSet::from([sound(6)]);
    });
}

/// Frames of 26 ms each.
fn mp3(frames: usize) -> Vec<u8> {
    let mut frame = vec![0xFF, 0xFB, 0x90, 0x00];
    frame.resize(417, 0);
    frame.repeat(frames)
}

/// Two seconds of Opus, as far as its pages say.
fn ogg() -> Vec<u8> {
    let page = |time: u64, body: &[u8]| {
        let mut page = b"OggS\0\0".to_vec();
        page.extend(time.to_le_bytes());
        page.extend([7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, body.len() as u8]);
        page.extend(body);
        page
    };
    let head = page(0, b"OpusHead\x01\x02\0\0\0\0\0\0\0\0\0");
    [head, page(96_000, &[1; 9])].concat()
}

/// A picture that says it moves, right after its size.
fn moving_png() -> Vec<u8> {
    let mut bytes = crate::support::images::png(8, 8, &[]);
    let control = [
        &8_u32.to_be_bytes()[..],
        b"acTL",
        &[0, 0, 0, 2, 0, 0, 0, 0],
        &[0; 4],
    ];
    bytes.splice(33..33, control.concat());
    bytes
}

pub(super) fn found<'a>(report: &'a [Difference], kind: &str) -> Vec<(&'a str, &'a str, i64)> {
    let some = report.iter().filter(|d| d.kind == kind);
    some.map(|d| (d.subject.as_str(), d.detail.as_str(), d.count))
        .collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn the_stickers_of_the_server_are_emoji_here() {
    let side = Side::new("expressions-stickers", small()).await;
    stickers_and_sounds(&side);
    let report = side.copy(only_pictures()).await;
    let here = side.state.store.list_custom_emoji().await.unwrap();
    let mut came = Vec::new();
    for n in 0..3 {
        let id = side.id(Kind::Emoji, sticker(n)).await.to_string();
        let emoji = here.iter().find(|e| e.id == id).unwrap();
        came.push((emoji.name.as_str(), emoji.animated));
    }
    let wanted = [("wavy_cat", false), ("wavy_cat_2", true), ("dance", true)];
    assert_eq!(came, wanted);
    assert_eq!(here.len(), side.fake.world().emoji.len() + 3);
    assert_eq!(
        found(&report, "stickers_as_emoji"),
        [("stickers", "3 copied as emoji", 3)]
    );
    let drawn = "it is a Lottie animation, which cannot become an emoji";
    assert_eq!(found(&report, "sticker_left_out"), [("Drawn", drawn, 1)]);
}

/// As many clips as people may add.
async fn fill(side: &Side) {
    sqlx::raw_sql(
        "INSERT INTO attachments (sha256, size, content_type, key_version, is_encrypted, filename, created_at)
         VALUES (zeroblob(32), 1, 'audio/mpeg', 0, 0, 'a.clip', 1);
         WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 48)
         INSERT INTO soundboard_clips (id, name, sha256, duration_ms, created_at)
         SELECT randomblob(16), 'mine ' || i, zeroblob(32), 100, 1 FROM n;",
    )
    .execute(&side.pool)
    .await
    .unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn the_sounds_of_the_server_are_in_the_soundboard() {
    let side = Side::new("expressions-sounds", small()).await;
    stickers_and_sounds(&side);
    fill(&side).await;
    let report = side.copy(only_pictures()).await;
    let here = side.state.store.list_sound_clips().await.unwrap();
    let horn = side.id(Kind::Emoji, side.fake.world().emoji[0]).await;
    let copied = here.iter().filter(|clip| !clip.name.starts_with("mine"));
    let shown = copied.map(|clip| {
        let emoji = clip.emoji.clone().unwrap_or_default();
        (clip.name.as_str(), emoji, clip.volume, clip.duration_ms)
    });
    assert_eq!(
        shown.collect::<Vec<_>>(),
        [
            ("Quack", horn.to_string(), 0.5, 1044),
            ("quack 2", "\u{1f986}".to_owned(), 1.0, 5224),
            ("soft", String::new(), 0.0, 1044),
            ("as ogg", String::new(), 1.0, 2000),
        ]
    );
    assert_eq!(
        found(&report, "sounds_copied"),
        [("soundboard-sounds", "4 came", 4)]
    );
    assert_eq!(found(&report, "sound_renamed"), [("quack", "quack 2", 1)]);
    let left_out = [
        ("far too long", "it is longer than a sound may be here", 1),
        ("gone", "Discord does not have it any more", 1),
        ("no sound at all", "its file cannot be played here", 1),
    ];
    assert_eq!(found(&report, "sound_left_out"), left_out);
    assert!(!about(&report, "kept_only").contains(&"soundboard-sounds"));
}

/// Makes a copy look as one that an older version made: its stickers and sounds are only listed,
/// the sounds under made-up numbers, and `lost` emoji are left out.
pub(super) async fn as_before(side: &Side, lost: &[u64]) {
    let mut gone: Vec<Uuid> = Vec::new();
    for id in (0..3).map(sticker).chain(lost.iter().copied()) {
        gone.push(side.id(Kind::Emoji, id).await);
        sqlx::query("DELETE FROM discord_objects WHERE kind = 'emoji_here' AND snowflake = ?")
            .bind(id as i64)
            .execute(&side.pool)
            .await
            .unwrap();
    }
    for id in gone {
        sqlx::query("DELETE FROM custom_emoji WHERE id = ?")
            .bind(id)
            .execute(&side.pool)
            .await
            .unwrap();
    }
    sqlx::raw_sql(
        "DELETE FROM copied_expressions;
         DELETE FROM soundboard_clips;
         DELETE FROM discord_objects WHERE kind = 'sound_here';
         UPDATE discord_objects SET snowflake = guild_id + snowflake % 100 WHERE kind = 'soundboard-sounds';
         UPDATE discord_imports SET report = json_set(report, '$.differences', json(
           '[{\"kind\":\"emoji_left_out\",\"subject\":\"x\",\"detail\":\"415\",\"count\":1},
             {\"kind\":\"kept_only\",\"subject\":\"soundboard-sounds\",\"detail\":\"7 kept\",\"count\":1},
             {\"kind\":\"kept_only\",\"subject\":\"webhooks\",\"detail\":\"1 kept\",\"count\":1}]'));",
    )
    .execute(&side.pool)
    .await
    .unwrap();
}

pub(super) async fn names(side: &Side) -> Vec<String> {
    let store = &side.state.store;
    let emoji = store.list_custom_emoji().await.unwrap().into_iter();
    let sounds = store.list_sound_clips().await.unwrap().into_iter();
    let mut names: Vec<_> = emoji
        .map(|e| e.name)
        .chain(sounds.map(|s| s.name))
        .collect();
    names.sort();
    names
}

#[tokio::test(flavor = "multi_thread")]
async fn a_space_copied_before_gets_what_was_kept_of_the_rest_once() {
    let mut side = Side::new("expressions-before", small()).await;
    stickers_and_sounds(&side);
    side.copy(only_pictures()).await;
    let all = names(&side).await;
    let emoji = side.fake.world().emoji.clone();
    as_before(&side, &emoji[3..5]).await;
    // Somebody removed one and calls another otherwise.
    let store = &side.state.store;
    let removed = side.id(Kind::Emoji, emoji[10]).await;
    store.delete_custom_emoji(EmojiId(removed)).await.unwrap();
    sqlx::query("UPDATE custom_emoji SET name = 'ours' WHERE id = ?")
        .bind(side.id(Kind::Emoji, emoji[11]).await)
        .execute(&side.pool)
        .await
        .unwrap();
    let mut wanted = all;
    wanted.retain(|name| name != "party_10" && name != "party_11");
    wanted.push("ours".to_owned());
    wanted.sort();

    // Discord wants to be left alone, then this server is started anew, then one step fails.
    side.fake
        .faults()
        .change(|plan| plan.no_pictures_for = 3600);
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(names(&side).await.len(), wanted.len() - 9);
    side.restarted().await;
    side.fake.faults().change(|plan| {
        plan.no_pictures_for = 0;
        // In each of its forms.
        plan.fails_first = HashMap::from([(emoji[4], 3)]);
    });
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(names(&side).await.len(), wanted.len() - 1);
    let waits = side.status().await.report.unwrap().differences;
    assert_eq!(about(&waits, "emoji_left_out"), ["Party_4"]);
    // Not before its time.
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(names(&side).await.len(), wanted.len() - 1);
    sqlx::query("UPDATE copied_expressions SET next_try_at = 0")
        .execute(&side.pool)
        .await
        .unwrap();
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(names(&side).await, wanted);

    let report = side.status().await.report.unwrap().differences;
    assert!(about(&report, "emoji_left_out").is_empty(), "{report:?}");
    assert_eq!(about(&report, "kept_only"), ["webhooks"]);
    assert_eq!(found(&report, "sounds_copied")[0].2, 4);
    assert_eq!(found(&report, "stickers_as_emoji")[0].2, 3);
    let asked = side.fake.faults().pictures_asked().len();
    let store = &side.state.store;
    for clip in store.list_sound_clips().await.unwrap() {
        let id = SoundClipId(clip.id.parse().unwrap());
        store.delete_sound_clip(id).await.unwrap();
    }
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(
        side.fake.faults().pictures_asked().len(),
        asked,
        "nothing comes twice"
    );
    assert_eq!(names(&side).await.len(), wanted.len() - 4);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_never_comes_is_given_up_and_a_new_copy_asks_again() {
    let side = Side::new("expressions-given-up", small()).await;
    let lost = side.fake.world().emoji[2];
    let failing = |times| HashMap::from([(lost, times)]);
    side.fake
        .faults()
        .change(|plan| plan.fails_first = failing(1000));
    side.copy(only_pictures()).await;
    for _ in 0..14 {
        sqlx::query("UPDATE copied_expressions SET next_try_at = 0")
            .execute(&side.pool)
            .await
            .unwrap();
        mend_expressions(&side.state).await.unwrap();
    }
    let report = side.status().await.report.unwrap().differences;
    let why = "Discord did not provide it for several days";
    assert_eq!(found(&report, "emoji_left_out"), [("Party_2", why, 1)]);
    side.fake
        .faults()
        .change(|plan| plan.fails_first = failing(0));
    let report = side.copy(only_pictures()).await;
    assert!(about(&report, "emoji_left_out").is_empty(), "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn copied_emoji_and_sounds_go_with_their_server() {
    let side = Side::new("expressions-removed", small()).await;
    stickers_and_sounds(&side);
    side.copy(only_pictures()).await;
    let name = side.status().await.guild.unwrap().1;
    side.imports()
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    while side
        .imports()
        .removal(&side.state)
        .await
        .unwrap()
        .is_none_or(|removal| removal.finished_at.is_none())
    {
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    mend_expressions(&side.state).await.unwrap();
    assert_eq!(names(&side).await, Vec::<String>::new());
    assert_eq!(
        side.count("SELECT COUNT(*) FROM copied_expressions").await,
        0
    );
}
