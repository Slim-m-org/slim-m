// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space that was copied by an older server is put right by itself, with the bot long gone.

use std::time::Duration;

use axum::http::StatusCode;
use serde_json::json;
use slimm_discord::ids::Kind;
use slimm_fake_discord::cdn::file_bytes;
use slimm_server::discord::import::{Options, spawn_resume};
use slimm_server::hub::Event;
use slimm_server::ids::RoleId;
use uuid::Uuid;

use super::api::{ask, owner};
use super::people_look::{profile, small, with_a_bot_that_left};
use super::world::Side;

const MARKED: &str = "SELECT COUNT(*) FROM server_meta WHERE key = 'copied_people_mended'";

/// A new copy, and what is done after it: nothing is left for the next start.
async fn copied(side: &Side, options: Options) {
    let marks = "SELECT COUNT(*) FROM server_meta WHERE key IN ('copied_people_mended', 'copied_roles_exact')";
    let expected = 1 + i64::from(options.avatars);
    side.copy(options).await;
    for _ in 0..1000 {
        if side.count(marks).await == expected {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("the next start would look again");
}

/// The start after an update of an older server, which left no such marks.
async fn updated(side: &Side) {
    let marks =
        "DELETE FROM server_meta WHERE key IN ('copied_people_mended', 'copied_roles_exact')";
    sqlx::query(marks).execute(&side.pool).await.unwrap();
    started(side).await;
}

/// What a start does, until it says that everything is right.
async fn started(side: &Side) {
    spawn_resume(side.state.clone());
    for _ in 0..2000 {
        if side.count(MARKED).await == 1 {
            return;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("never put right");
}

async fn run(side: &Side, sql: &'static str) {
    let done = sqlx::query(sql).execute(&side.pool).await.unwrap();
    assert!(done.rows_affected() > 0, "{sql}");
}

async fn picture(side: &Side, account: Uuid) -> Vec<u8> {
    let media = &side.state.media;
    media.read_avatar(&account.to_string()).await.unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_bot_that_answered_is_one_again_and_a_webhook_stays_one() {
    let side = Side::new("import-mend-kinds", small()).await;
    side.with_keeper().await;
    let bot = with_a_bot_that_left(&side);
    copied(&side, Options::default()).await;
    let bot = side.id(Kind::User, bot).await;
    let hook = side.fake.world().people.webhook_id(0);
    let hook = side.id(Kind::User, hook).await;
    sqlx::query("UPDATE imported_people SET is_webhook = 1 WHERE user_id = ?")
        .bind(bot)
        .execute(&side.pool)
        .await
        .unwrap();
    assert_eq!(profile(&side, bot).await["is_webhook"], true);

    // The token went with the copy, and Discord does not know the bot any more.
    side.fake.faults().change(|plan| plan.token_revoked = true);
    updated(&side).await;
    let shown = profile(&side, bot).await;
    assert!(
        shown["is_bot"] == true && shown["is_webhook"] == false,
        "{shown}"
    );
    assert_eq!(profile(&side, hook).await["is_webhook"], true);
}

const USUAL_OLD: &str =
    "UPDATE imported_people SET avatar_stored = avatar WHERE avatar IS NOT NULL";
/// People, webhooks aside, whose picture is still the small one of an older server.
const STILL_OLD: &str = "SELECT COUNT(*) FROM imported_people
    WHERE avatar_stored NOT LIKE '%size=512' AND is_webhook = 0";

#[tokio::test(flavor = "multi_thread")]
async fn pictures_of_the_server_replace_the_usual_ones() {
    let side = Side::new("import-mend-pictures", small()).await;
    side.with_keeper().await;
    let people = side.fake.world().people;
    let (has_one, had_one, has_none) = (people.id(5), people.id(6), people.id(9));
    side.fake.set_member_picture(has_one, "5512");
    side.fake.set_member_picture(had_one, "gone");
    copied(&side, Options::default()).await;
    let usual = file_bytes(had_one, "picture.png");
    let has_one = side.id(Kind::User, has_one).await;
    let had_one = side.id(Kind::User, had_one).await;
    let new = file_bytes(5512, "picture.png");
    assert_eq!(picture(&side, has_one).await, new);
    assert_eq!(picture(&side, had_one).await, usual, "in a new copy too");

    // As an older server left it: everybody's usual picture, under its name alone.
    let old = file_bytes(1, "picture.png");
    side.fake.faults().change(|plan| {
        plan.gone_files.insert(has_none);
    });
    let has_none = side.id(Kind::User, has_none).await;
    let hook = side.id(Kind::User, people.webhook_id(0)).await;
    for account in [has_one, had_one, has_none, hook] {
        let media = &side.state.media;
        let written = media.write_avatar(&account.to_string(), old.clone()).await;
        written.unwrap();
    }
    run(&side, USUAL_OLD).await;
    side.fake.faults().change(|plan| plan.token_revoked = true);
    updated(&side).await;
    assert_eq!(picture(&side, has_one).await, new);
    assert_eq!(picture(&side, had_one).await, usual);
    assert_eq!(picture(&side, has_none).await, old, "better than none");
    assert_eq!(side.count(STILL_OLD).await, 1, "only the one that is gone");
    assert_eq!(picture(&side, hook).await, old, "nobody sees that one");
}

/// How many requests for a picture were refused, once no more come.
async fn refused(side: &Side) -> u64 {
    let count = || side.fake.faults().file_store().pictures_refused;
    let mut before = 0;
    for _ in 0..30 {
        tokio::time::sleep(Duration::from_millis(2500)).await;
        let now = count();
        if now > 0 && now == before {
            return now;
        }
        before = now;
    }
    panic!("still asking after {before}");
}

/// A Space of an older server whose pictures cannot be had now, and how often it asked.
async fn shut_out(prefix: &str, seconds: u64) -> (Side, u64) {
    let mut side = Side::new(prefix, small()).await;
    side.with_keeper().await;
    copied(&side, Options::default()).await;
    run(&side, USUAL_OLD).await;
    run(
        &side,
        "DELETE FROM server_meta WHERE key = 'copied_people_mended'",
    )
    .await;
    side.fake.faults().change(|plan| {
        plan.no_pictures = seconds == 0;
        plan.no_pictures_for = seconds;
    });
    // Nothing that the copy still had to tell is heard.
    side.restarted().await;
    let mut heard = side.state.hub.subscribe();
    spawn_resume(side.state.clone());
    let asked = refused(&side).await;
    assert_eq!(side.count(MARKED).await, 0, "not done");
    while let Ok(event) = heard.try_recv() {
        let is_news = matches!(event, Event::ImportedPeopleChanged);
        assert!(!is_news, "no picture came");
    }
    (side, asked)
}

/// The next start, when pictures are handed out again.
async fn comes_later(mut side: Side) {
    side.fake.faults().change(|plan| {
        plan.no_pictures = false;
        plan.no_pictures_for = 0;
    });
    assert!(side.count(STILL_OLD).await > 10);
    side.restarted().await;
    started(&side).await;
    assert_eq!(side.count(STILL_OLD).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_file_store_out_of_reach_is_left_alone_until_the_next_start() {
    let (side, asked) = shut_out("import-mend-away", 1).await;
    // Each twice, and two at a time.
    assert!((10..=14).contains(&asked), "{asked}");
    comes_later(side).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_file_store_that_refuses_everything_is_no_success() {
    let (side, _) = shut_out("import-mend-refused", 0).await;
    comes_later(side).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn pictures_nobody_asked_for_are_not_fetched_later_either() {
    let side = Side::new("import-mend-none", small()).await;
    side.with_keeper().await;
    let options = Options {
        avatars: false,
        ..Options::default()
    };
    copied(&side, options).await;
    updated(&side).await;
    let stored = "SELECT COUNT(*) FROM imported_people WHERE avatar_stored IS NOT NULL";
    assert_eq!(side.count(stored).await, 0);
}

/// The index and the exact colour.
type Look = (Option<i64>, Option<i64>);

async fn look(side: &Side, role: u64) -> Look {
    let id = RoleId(side.id(Kind::Role, role).await);
    let here = side.state.store.list_roles().await.unwrap();
    let role = here.iter().find(|one| one.id == id).unwrap();
    (role.color, role.color_rgb)
}

async fn set_look(side: &Side, role: u64, (index, exact): Look) {
    let done = sqlx::query("UPDATE roles SET color = ?, color_rgb = ? WHERE id = ?")
        .bind(index)
        .bind(exact)
        .bind(side.id(Kind::Role, role).await)
        .execute(&side.pool)
        .await;
    assert_eq!(done.unwrap().rows_affected(), 1);
}

const WHITE: i64 = 0xFF_FFFF;
const RED: i64 = 0xFF_0000;
/// Two that share their nearest index.
const DEEP_RED: i64 = 0xF0_0010;

#[tokio::test(flavor = "multi_thread")]
async fn copied_roles_have_the_exact_colour_of_discord() {
    let side = Side::new("import-exact-colours", small()).await;
    side.with_keeper().await;
    let roles = side.fake.world().roles.clone();
    let colours = [WHITE, RED, DEEP_RED, 0x01_0101];
    for (role, colour) in roles[1..].iter().zip(colours) {
        side.fake.set_role_colour(*role, colour as u32);
    }
    side.fake.set_role_colour(roles[5], 0);
    copied(&side, Options::default()).await;
    for (role, expected) in roles[1..]
        .iter()
        .zip([10, 6, 6, 10].into_iter().zip(colours))
    {
        let expected = (Some(expected.0), Some(expected.1));
        assert_eq!(look(&side, *role).await, expected);
    }
    assert_eq!(look(&side, roles[5]).await, (None, None), "no colour there");
}

#[tokio::test(flavor = "multi_thread")]
async fn older_copies_get_the_exact_colour_once_unless_somebody_chose_another() {
    let side = Side::new("import-mend-colours", small()).await;
    side.with_keeper().await;
    let roles = side.fake.world().roles.clone();
    let (white, neutral, chosen, own, cleared, red) =
        (roles[1], roles[2], roles[3], roles[4], roles[5], roles[6]);
    for role in [white, neutral, chosen, own, cleared] {
        side.fake.set_role_colour(role, WHITE as u32);
    }
    side.fake.set_role_colour(red, RED as u32);
    copied(&side, Options::default()).await;
    // White was pink at first, and neutral later.
    set_look(&side, white, (Some(8), None)).await;
    set_look(&side, neutral, (Some(10), None)).await;
    set_look(&side, chosen, (Some(3), None)).await;
    set_look(&side, own, (Some(6), Some(DEEP_RED))).await;
    set_look(&side, cleared, (None, None)).await;
    set_look(&side, red, (Some(6), None)).await;
    let mut heard = side.state.hub.subscribe();
    updated(&side).await;
    for (role, expected) in [
        (white, (Some(10), Some(WHITE))),
        (neutral, (Some(10), Some(WHITE))),
        (chosen, (Some(3), None)),
        (own, (Some(6), Some(DEEP_RED))),
        (cleared, (None, None)),
        (red, (Some(6), Some(RED))),
    ] {
        assert_eq!(look(&side, role).await, expected);
    }
    let mut told = 0;
    while let Ok(event) = heard.try_recv() {
        told += usize::from(matches!(event.into_inner(), Event::RoleChanged { .. }));
    }
    assert_eq!(told, 3, "open apps draw those three again");

    // Whoever wants that very index from now on keeps it, whatever is copied later.
    set_look(&side, white, (Some(10), None)).await;
    copied(&side, Options::default()).await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(look(&side, white).await, (Some(10), None));
}

/// Its pictures are right already, so nothing else is looked at again.
#[tokio::test(flavor = "multi_thread")]
async fn a_space_that_was_put_right_before_exact_colours_gets_them_too() {
    let side = Side::new("import-mend-colours-late", small()).await;
    side.with_keeper().await;
    let (red, pink) = (side.fake.world().roles[1], side.fake.world().roles[2]);
    side.fake.set_role_colour(red, RED as u32);
    side.fake.set_role_colour(pink, WHITE as u32);
    copied(&side, Options::default()).await;
    set_look(&side, red, (Some(6), None)).await;
    // White was made neutral then, so a pink one is somebody's choice.
    set_look(&side, pink, (Some(8), None)).await;
    let marks =
        "UPDATE server_meta SET key = 'copied_roles_recoloured' WHERE key = 'copied_roles_exact'";
    run(&side, marks).await;
    spawn_resume(side.state.clone());
    for _ in 0..1000 {
        if look(&side, red).await.1.is_some() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert_eq!(look(&side, red).await, (Some(6), Some(RED)));
    assert_eq!(look(&side, pink).await, (Some(8), None));
}

/// The first copy lays roles in their exact colour long before it ends.
#[tokio::test(flavor = "multi_thread")]
async fn a_colour_chosen_while_the_first_copy_runs_is_kept() {
    let side = Side::new("import-mend-colours-midway", small()).await;
    side.with_keeper().await;
    let (red, white) = (side.fake.world().roles[1], side.fake.world().roles[2]);
    side.fake.set_role_colour(red, RED as u32);
    side.fake.set_role_colour(white, WHITE as u32);
    side.begin_agreed().await;
    side.start(Options::default()).await;
    side.until(|status| status.progress.messages > 0).await;
    side.fake.faults().change(|plan| plan.latency_ms = 300);
    assert_eq!(look(&side, red).await, (Some(6), Some(RED)));

    let token = owner(&side).await;
    // The quick choices nearest to what they have, as an older app sends them.
    for (role, index) in [(red, 6), (white, 10)] {
        let path = format!("/roles/{}", side.id(Kind::Role, role).await);
        let (status, _) = ask(&side, &token, ("PATCH", &path), json!({"color": index})).await;
        assert_eq!(status, StatusCode::OK);
    }
    assert_eq!(side.status().await.state, "running", "too late to say");
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    side.done().await;
    // What is done after a copy sets this mark last.
    for _ in 0..1000 {
        if side.count(MARKED).await == 1 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert_eq!(side.count(MARKED).await, 1);
    assert_eq!(look(&side, red).await, (Some(6), None));
    assert_eq!(look(&side, white).await, (Some(10), None));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_paused_copy_keeps_no_pictures_from_coming() {
    let mut side = Side::new("import-mend-paused", small()).await;
    side.with_keeper().await;
    copied(&side, Options::default()).await;
    run(&side, USUAL_OLD).await;
    run(
        &side,
        "DELETE FROM server_meta WHERE key = 'copied_people_mended'",
    )
    .await;
    side.begin_agreed().await;
    let paused = "UPDATE discord_imports SET state = 'paused', phase = 'history',
         problem = 'this server has no room left for files' WHERE state = 'ready'";
    run(&side, paused).await;
    side.restarted().await;
    started(&side).await;
    assert_eq!(side.count(STILL_OLD).await, 0);
}
