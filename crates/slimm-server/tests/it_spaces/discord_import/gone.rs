// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was deleted or changed on Discord after it was copied, and what waits for an
//! administrator.

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Gone, Options, Refusal, spawn_resume};
use slimm_server::hub::Event;
use slimm_server::ids::{ChannelId, MessageId};
use slimm_server::store::NewMessage;
use uuid::Uuid;

use super::world::{Side, about};

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

fn quick() -> Options {
    Options {
        files: false,
        avatars: false,
        identity: false,
        ..Options::default()
    }
}

fn full() -> Options {
    Options {
        check: Check::Full,
        ..quick()
    }
}

async fn asked(side: &Side) -> Vec<Gone> {
    side.imports().gone(&side.state).await.unwrap()
}

async fn answer(side: &Side, gone: &Gone, delete: bool) {
    let imports = side.imports();
    imports
        .answer_gone(&side.state, (gone.channel, gone.question), delete)
        .await
        .unwrap();
}

/// Waits until everything that was agreed to is deleted.
async fn carried_out(side: &Side) {
    for _ in 0..1000 {
        if asked(side).await.iter().all(|gone| !gone.is_going) {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    panic!("still deleting");
}

async fn is_open(side: &Side, channel: u64) -> bool {
    let id = ChannelId(side.id(Kind::Channel, channel).await);
    side.state.store.channel(id).await.unwrap().is_some()
}

/// Deletes everything that was ever said in a channel.
fn empty(side: &Side, at: usize) -> usize {
    let channel = &side.fake.world().channels[at];
    let all = side.expected(channel);
    for id in &all {
        side.fake.delete(channel.id, *id);
    }
    all.len()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_plain_second_copy_honours_deletions_and_edits() {
    let side = Side::new("import-later-gone", small()).await;
    let general = &side.fake.world().channels[6];
    let said = side.fake.say(general.id, 3, "a word too many");
    side.fake.say(general.id, 4, "an answer");
    side.copy(quick()).await;
    let gone = side.expected(general)[40];
    side.fake.delete(general.id, gone);
    side.fake.edit(general.id, said, "a word");
    side.copy(quick()).await;
    assert!(!side.held(general.id).await.contains(&gone));
    side.assert_same().await;
    let id = side.id(Kind::Message, said).await;
    let text: String = sqlx::query_scalar("SELECT content FROM messages WHERE id = ?")
        .bind(id)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(text, "a word");
}

#[tokio::test(flavor = "multi_thread")]
async fn the_only_message_of_a_thread_goes_when_it_was_deleted() {
    let side = Side::new("import-only-one", small()).await;
    let general = &side.fake.world().channels[6];
    let on = side.expected(general)[30];
    let thread = side.fake.open_thread(general.id, Some(on), "short");
    let said = side.fake.say(thread, 5, "please forget this");
    side.copy(quick()).await;
    assert_eq!(side.held(thread).await, [said]);
    side.fake.delete(thread, said);
    let report = side.copy(full()).await;
    assert_eq!(side.held(thread).await, Vec::<u64>::new());
    assert_eq!(about(&report, "many_gone").len(), 0);
    let emptied = report.iter().find(|d| d.kind == "emptied").unwrap();
    assert_eq!((emptied.subject.as_str(), emptied.count), ("short", 1));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_quarter_of_a_channel_that_was_deleted_goes_without_asking() {
    let side = Side::new("import-quarter", small()).await;
    side.copy(quick()).await;
    let general = &side.fake.world().channels[6];
    let theirs: Vec<u64> = side.expected(general).into_iter().step_by(4).collect();
    assert!(theirs.len() > 120, "{}", theirs.len());
    for id in &theirs {
        side.fake.delete(general.id, *id);
    }
    side.copy(quick()).await;
    side.assert_same().await;
    assert_eq!(asked(&side).await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_large_channel_that_is_suddenly_empty_waits_for_an_administrator() {
    let side = Side::new("import-emptied", small()).await;
    side.copy(quick()).await;
    let off_topic = &side.fake.world().channels[7];
    let threads = side.fake.world().threads();
    let threads: Vec<_> = threads.filter(|t| t.parent == Some(off_topic.id)).collect();
    let all = empty(&side, 7);
    assert!(all > 100, "{all}");
    let report = side.copy(quick()).await;
    assert_eq!(side.held(off_topic.id).await.len(), all);
    assert_eq!(about(&report, "many_gone"), ["off-topic"]);
    let question = asked(&side).await.remove(0);
    let said = (question.name.as_str(), question.messages as usize);
    assert_eq!(said, ("off-topic", all));
    assert!(!question.is_deleted && !question.is_going);

    // Kept, it is not asked again, and what is deleted after that still goes.
    answer(&side, &question, false).await;
    let new = side.fake.say(off_topic.id, 3, "a new beginning");
    side.copy(quick()).await;
    let held = side.held(off_topic.id).await;
    assert_eq!((held.len(), held.last()), (all + 1, Some(&new)));
    assert_eq!(asked(&side).await, []);
    let again = side.imports();
    let old = (question.channel, question.question);
    let again = again.answer_gone(&side.state, old, true).await;
    assert!(matches!(again, Err(Refusal::Conflict(_))));
    for thread in threads {
        let held = side.held(thread.id).await;
        assert_eq!(held, side.expected(thread), "{}", thread.name);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_administrator_has_an_emptied_channel_emptied_here() {
    let side = Side::new("import-emptied-yes", small()).await;
    side.copy(quick()).await;
    let off_topic = side.fake.world().channels[7].id;
    empty(&side, 7);
    side.copy(quick()).await;
    let new = side.fake.say(off_topic, 3, "said after the question");
    let question = asked(&side).await.remove(0);
    answer(&side, &question, true).await;
    carried_out(&side).await;
    assert_eq!(side.held(off_topic).await, Vec::<u64>::new());
    assert!(is_open(&side, off_topic).await);
    side.copy(quick()).await;
    assert_eq!(side.held(off_topic).await, [new]);
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn channels_and_threads_deleted_on_discord_are_one_question_each() {
    let mut side = Side::new("import-channel-gone", small()).await;
    side.copy(quick()).await;
    let world = side.fake.world();
    let (general, memes, archive) = (&world.channels[6], &world.channels[8], &world.channels[22]);
    let thread = world.threads().find(|t| t.parent == Some(general.id));
    let (thread, memes, archive) = (thread.unwrap().id, memes.id, archive.id);
    for channel in [thread, memes, archive] {
        side.fake.remove_channel(channel);
    }
    let report = side.copy(quick()).await;
    assert_eq!(about(&report, "channel_gone").len(), 3, "{report:?}");
    let questions = asked(&side).await;
    assert_eq!(questions.len(), 3, "{questions:?}");
    assert!(questions.iter().all(|gone| gone.is_deleted));
    assert!(!side.held(memes).await.is_empty() && is_open(&side, memes).await);
    // The next copy says nothing about them a second time.
    let report = side.copy(quick()).await;
    assert_eq!(about(&report, "channel_gone").len(), 0);

    // Somebody here wrote in one of them, and that keeps it.
    let id = |channel| side.id(Kind::Channel, channel);
    let (memes_here, archive_here) = (id(memes).await, id(archive).await);
    let mine = MessageId(Uuid::now_v7());
    let message = NewMessage::plain(ChannelId(archive_here), side.admin, mine, "said here");
    side.state.store.send_message(message).await.unwrap();
    // The process dies between the answer and the work.
    sqlx::query("UPDATE discord_gone SET state = 'deleting'")
        .execute(&side.pool)
        .await
        .unwrap();
    side.restarted().await;
    // Read all the time, because a deletion waits for whoever is behind.
    let mut heard = side.state.hub.subscribe();
    let (tells, mut closed) = tokio::sync::mpsc::unbounded_channel();
    tokio::spawn(async move {
        while let Ok(event) = heard.recv().await {
            if let Event::ChannelDeleted { channel_id } = event {
                tells.send(channel_id.0).ok();
            }
        }
    });
    spawn_resume(side.state.clone());
    carried_out(&side).await;
    let closed: Vec<Uuid> = std::iter::from_fn(|| closed.try_recv().ok()).collect();
    // Whoever has the one open that stays keeps it open.
    assert!(closed.contains(&memes_here));
    assert!(!closed.contains(&archive_here));
    assert_eq!(asked(&side).await, []);
    for channel in [thread, memes, archive] {
        assert_eq!(side.held(channel).await, Vec::<u64>::new());
    }
    assert!(!is_open(&side, memes).await && !is_open(&side, thread).await);
    assert!(is_open(&side, archive).await);
    let left: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM messages WHERE channel_id IN (?, ?) AND deleted_at IS NULL",
    )
    .bind(memes_here)
    .bind(archive_here)
    .fetch_all(&side.pool)
    .await
    .unwrap();
    assert_eq!(left, [mine.0]);
    // Another copy brings none of it back.
    side.copy(quick()).await;
    assert!(!is_open(&side, memes).await);
    assert_eq!(asked(&side).await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn half_a_reading_deletes_nothing() {
    let side = Side::new("import-half", small()).await;
    side.copy(quick()).await;
    let general = &side.fake.world().channels[6];
    let before = side.held(general.id).await;
    let all = side.expected(general);
    // Missing among the newest, which are read; then the bot loses the rest.
    side.fake.delete(general.id, all[all.len() - 20]);
    side.fake.hide_history_after(general.id, 4);
    let report = side.copy(full()).await;
    assert!(about(&report, "no_access").contains(&"general"));
    assert_eq!(side.held(general.id).await, before);
}
