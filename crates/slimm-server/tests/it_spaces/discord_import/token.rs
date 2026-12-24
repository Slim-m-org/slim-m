// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A token Discord refuses, and the copy that goes on with another one of the same bot.

use std::time::Duration;

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_fake_discord::rest::TOKEN;
use slimm_server::discord::import::{self, Imports, Options, Refusal, SourceConfig, Status};
use slimm_server::ids::ChannelId;

use super::world::{SPACE, Side, config};

const NEW: &str = "another.token.for-tests";

fn small() -> Spec {
    Spec {
        messages: 300,
        ..Spec::default()
    }
}

/// The bot's owner made a new token at Discord, so the old one stopped working.
fn reset(side: &Side) {
    side.fake
        .faults()
        .change(|plan| plan.new_token = Some(NEW.to_owned()));
}

fn asks_for_a_token(status: &Status) -> bool {
    status.problem_code.as_deref() == Some("token_refused")
}

async fn tokens(side: &Side) -> i64 {
    side.count("SELECT COUNT(*) FROM discord_imports WHERE token IS NOT NULL")
        .await
}

#[tokio::test(flavor = "multi_thread")]
async fn a_token_refused_in_the_middle_waits_for_another_and_goes_on_where_it_was() {
    let mut side = Side::new("import-token-middle", Spec::default()).await;
    side.begin_agreed().await;
    let give = async |side: &Side, token| side.imports().give_token(&side.state, token).await;
    // Nothing asks for one yet, and a running copy keeps the token it has.
    assert!(matches!(
        give(&side, TOKEN).await,
        Err(Refusal::Conflict(_))
    ));
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    reset(&side);
    let status = side.until(asks_for_a_token).await;
    assert_eq!((status.state, status.invite), ("paused", None));
    assert!(status.progress.messages > 200);
    assert_eq!(tokens(&side).await, 0);
    side.restarted().await;
    let again = side.imports().start(&side.state, None).await;
    assert!(matches!(again, Err(Refusal::Conflict(_))), "{again:?}");
    assert!(asks_for_a_token(&side.status().await));

    assert!(give(&side, "no.such.token").await.is_err());
    side.fake.faults().change(|plan| plan.is_other_bot = true);
    let registered = || -> u64 {
        let asked = side.fake.asked();
        let commands = asked.iter().filter(|(route, _)| route.contains("commands"));
        commands.map(|(_, times)| times).sum()
    };
    let before = registered();
    assert!(before > 0);
    let other = give(&side, NEW).await;
    assert_eq!(registered(), before, "the other bot's own command is gone");
    assert!(matches!(other, Err(Refusal::Conflict(_))), "{other:?}");
    assert!(asks_for_a_token(&side.status().await));
    assert_eq!(tokens(&side).await, 0);

    side.fake.faults().change(|plan| {
        plan.is_other_bot = false;
        plan.latency_ms = 0;
    });
    let status = give(&side, NEW).await.unwrap();
    assert_eq!((status.state, status.problem_code), ("running", None));
    side.done().await;
    side.assert_same().await;
    assert_eq!(tokens(&side).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_token_refused_before_the_start_changes_nothing_else() {
    let side = Side::new("import-token-early", small()).await;
    side.begin().await;
    reset(&side);
    assert!(side.imports().renew_code(&side.state).await.is_err());
    let status = side.status().await;
    assert!(asks_for_a_token(&status));
    assert_eq!((status.state, status.code), ("waiting", None));
    let status = side.imports().give_token(&side.state, NEW).await.unwrap();
    assert!(status.code.is_some() && status.problem.is_none());
    side.agree().await;

    side.fake.faults().change(|plan| plan.new_token = None);
    assert!(side.imports().choices(&side.state).await.is_err());
    let status = side.status().await;
    assert!(asks_for_a_token(&status));
    assert_eq!(status.state, "ready");
    let status = side.imports().give_token(&side.state, TOKEN).await;
    assert_eq!(status.unwrap().state, "ready");
    assert!(side.imports().choices(&side.state).await.is_ok());
}

/// Whoever moves a server connects the bot first and lets it in after, with this address.
#[tokio::test(flavor = "multi_thread")]
async fn a_bot_in_no_server_is_taken_and_its_invitation_handed_out() {
    let side = Side::new("import-token-invite", small()).await;
    side.fake.remove_bot();
    let begun = side.begin().await;
    assert_eq!((begun.state, begun.problem), ("waiting", None));
    let bot = side.fake.world().people.id(1);
    let expected = format!(
        "https://discord.com/oauth2/authorize?client_id={bot}&scope=bot+applications.commands&permissions=8"
    );
    assert_eq!(begun.invite, Some(expected));
    side.imports().cancel(&side.state).await.unwrap();
    assert_eq!(side.status().await.invite, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn numbers_that_take_long_come_with_a_later_look() {
    let side = Side::new("import-count-late", small()).await;
    let world = side.fake.world();
    let talks = world.channels.iter().filter(|c| c.kind == 0 && c.size > 0);
    // The largest are asked for first, and Discord answers one after another.
    let slow = talks.min_by_key(|c| c.size).unwrap().id;
    let large = world.channels[6].id;
    side.fake.faults().change(|plan| {
        plan.held_counts.insert(slow);
    });
    side.begin_agreed().await;
    let look = async || {
        let choices = side.imports().choices(&side.state).await.unwrap();
        let find = |id: u64| choices.iter().find(|c| c.id.0 == id).unwrap();
        assert!(find(large).messages.is_some());
        (find(slow).messages, find(slow).is_counting)
    };
    assert_eq!(look().await, (None, true));
    // The first look waited for it, the next ones do not.
    let since = std::time::Instant::now();
    assert_eq!(look().await, (None, true));
    assert!(since.elapsed().as_secs() < 5);
    side.fake.faults().change(|plan| plan.held_counts.clear());
    let held = async || {
        for _ in 0..100 {
            let (messages, is_counting) = look().await;
            if !is_counting {
                return messages;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("it is still being counted");
    };
    assert!(held().await.is_some_and(|messages| messages > 0));
}

#[tokio::test(flavor = "multi_thread")]
async fn copying_again_begins_with_what_was_chosen_before() {
    let side = Side::new("import-again-choice", small()).await;
    let world = side.fake.world();
    let (chosen, other) = (world.channels[6].id, world.channels[7].id);
    side.begin_agreed().await;
    let first = side.status().await.options;
    assert!(first.channels.is_none() && first.identity);
    let choices = side.imports().choices(&side.state).await.unwrap();
    assert!(choices.iter().all(|c| !c.is_new));
    side.start(Options {
        channels: Some(vec![slimm_discord::ids::Snowflake(chosen)]),
        avatars: false,
        everyone_rights: true,
        ..Options::default()
    })
    .await;
    side.done().await;

    let category = Some(world.channels[0].id);
    let new = side.fake.add_channel(category, "brand-new", &[]);
    side.begin_agreed().await;
    let again = side.status().await.options;
    let channels = again.channels.clone().unwrap();
    assert_eq!(channels.iter().map(|c| c.0).collect::<Vec<_>>(), [chosen]);
    assert!(!again.identity && !again.everyone_rights && !again.avatars && again.files);
    let choices = side.imports().choices(&side.state).await.unwrap();
    let is_new: Vec<_> = choices.iter().filter(|c| c.is_new).collect();
    assert_eq!(is_new.iter().map(|c| c.id.0).collect::<Vec<_>>(), [new]);
    // Started without another word, that is what it copies.
    let late = side.fake.say(chosen, 3, "said since");
    side.imports().start(&side.state, None).await.unwrap();
    side.done().await;
    assert!(side.held(chosen).await.contains(&late));
    let other = ChannelId(side.id(Kind::Channel, other).await);
    assert!(side.state.store.channel(other).await.unwrap().is_none());
}

#[tokio::test(flavor = "multi_thread")]
async fn the_time_it_took_leaves_out_when_it_rested() {
    let side = Side::new("import-seconds", small()).await;
    side.begin_agreed().await;
    // It worked for ten minutes of the last day.
    let sql = "UPDATE discord_imports SET created_at = created_at - 86400000, active_ms = 600000";
    sqlx::query(sql).execute(&side.pool).await.unwrap();
    side.start(Options::default()).await;
    let report = side.done().await.report.unwrap();
    assert!((600..660).contains(&report.seconds), "{}", report.seconds);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_token_does_not_help_a_copy_nobody_agrees_to_any_more() {
    let side = Side::new("import-token-ended", small()).await;
    side.begin_agreed().await;
    reset(&side);
    assert!(side.imports().choices(&side.state).await.is_err());
    assert!(asks_for_a_token(&side.status().await));
    // Nobody listened when the server changed hands.
    side.fake.give_to(side.fake.world().people.id(2));
    let given = side.imports().give_token(&side.state, NEW).await;
    assert!(matches!(given, Err(Refusal::Conflict(_))), "{given:?}");
    let status = side.status().await;
    assert_eq!(status.state, "failed", "{status:?}");
    assert_eq!(tokens(&side).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_token_is_refused_when_nobody_knows_whose_it_was() {
    let side = Side::new("import-token-unknown", small()).await;
    side.begin_agreed().await;
    reset(&side);
    assert!(side.imports().choices(&side.state).await.is_err());
    let sql = "UPDATE discord_imports SET application = NULL";
    sqlx::query(sql).execute(&side.pool).await.unwrap();
    let given = side.imports().give_token(&side.state, NEW).await;
    assert!(matches!(given, Err(Refusal::Conflict(_))), "{given:?}");
    assert!(asks_for_a_token(&side.status().await));
}

#[tokio::test(flavor = "multi_thread")]
async fn pausing_does_not_hide_that_a_token_is_needed() {
    let side = Side::new("import-token-pause", Spec::default()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 50);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 0).await;
    // The copy stops by itself while the pause is on its way.
    let mut writes = side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let refused = async {
        tokio::time::sleep(Duration::from_millis(300)).await;
        let sql = "UPDATE discord_imports SET state = 'paused', problem_code = 'token_refused', token = NULL";
        sqlx::query(sql).execute(&mut *writes).await.unwrap();
        writes.commit().await.unwrap();
    };
    let (paused, ()) = tokio::join!(side.imports().pause(&side.state), refused);
    assert!(paused.is_err());
    assert!(asks_for_a_token(&side.status().await));
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_counted_any_more_once_it_copies() {
    let side = Side::new("import-count-stops", small()).await;
    let talks = side.fake.world().channels.iter();
    let talks = talks.filter(|c| c.kind == 0 && c.size > 0);
    let slow = talks.min_by_key(|c| c.size).unwrap().id;
    side.fake.faults().change(|plan| {
        plan.held_counts.insert(slow);
    });
    side.begin_agreed().await;
    let counting = async || {
        let choices = side.imports().choices(&side.state).await.unwrap();
        choices.iter().any(|c| c.is_counting)
    };
    assert!(counting().await);
    side.fake.faults().change(|plan| plan.latency_ms = 50);
    side.start(Options::default()).await;
    assert!(!counting().await);
}

#[tokio::test(flavor = "multi_thread")]
async fn going_on_after_a_restart_is_given_up_after_an_hour() {
    let mut side = Side::new("import-gives-up", small()).await;
    side.begin_agreed().await;
    side.restarted().await;
    // It was running, and every try fails.
    let sql =
        "UPDATE discord_imports SET state = 'running', phase = 'history', token = 'enc1:broken'";
    sqlx::query(sql).execute(&side.pool).await.unwrap();
    let hour = Duration::from_secs(60 * 60);
    assert!(import::go_on(&side.state, hour - Duration::from_secs(1)).await);
    assert_eq!(side.status().await.state, "running");
    assert!(!import::go_on(&side.state, hour).await);
    let status = side.status().await;
    assert_eq!(status.state, "paused");
    assert_eq!(status.problem_code.as_deref(), Some("server_problem"));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_late_word_about_the_old_token_does_not_cost_the_new_one() {
    let side = Side::new("import-token-late", small()).await;
    side.begin_agreed().await;
    reset(&side);
    side.fake.faults().change(|plan| plan.latency_ms = 1500);
    let late = side.imports().choices(&side.state);
    let given = async {
        tokio::time::sleep(Duration::from_millis(300)).await;
        side.fake.faults().change(|plan| plan.latency_ms = 0);
        // Another request was refused first.
        side.imports().halt().await;
        let sql = "UPDATE discord_imports SET token = NULL, problem_code = 'token_refused'";
        sqlx::query(sql).execute(&side.pool).await.unwrap();
        side.imports().give_token(&side.state, NEW).await.unwrap()
    };
    let (late, given) = tokio::join!(late, given);
    assert!(late.is_err());
    assert_eq!((given.state, given.problem_code), ("ready", None));
    let status = side.status().await;
    assert_eq!((status.state, status.problem_code), ("ready", None));
    assert!(side.imports().choices(&side.state).await.is_ok());
}

#[tokio::test(flavor = "multi_thread")]
async fn signing_in_that_takes_too_long_makes_room_for_the_next() {
    let mut side = Side::new("import-token-slow", small()).await;
    let config = SourceConfig {
        sign_in_within: Duration::from_secs(1),
        ..config(&side.base)
    };
    side.state.discord_imports = Imports::with(config);
    side.fake.faults().change(|plan| plan.latency_ms = 60_000);
    let begin = side
        .imports()
        .begin(&side.state, side.admin, TOKEN, (SPACE, None));
    let refused = tokio::time::timeout(Duration::from_secs(20), begin).await;
    let Ok(Err(Refusal::Discord(why))) = refused else {
        panic!("{refused:?}");
    };
    assert!(why.contains("try again"), "{why}");
    side.fake.faults().change(|plan| plan.latency_ms = 0);
    let next = tokio::time::timeout(Duration::from_secs(20), side.begin()).await;
    assert_eq!(next.unwrap().state, "waiting");
    side.agree().await;
    assert_eq!(side.fake.sessions(), 1);
}
