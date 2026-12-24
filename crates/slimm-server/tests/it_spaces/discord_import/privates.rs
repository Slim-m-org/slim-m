// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private threads of Discord are private threads here, seen by those who are in them there.

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{self, Options};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::Channel;
use uuid::Uuid;

use super::claims::{links, until};
use super::world::{Side, about, linked};

struct Talk {
    side: Side,
    general: u64,
    thread: u64,
    said: u64,
    /// Linked with their Discord account before the copy, and in the thread there.
    robin: UserId,
    /// Linked as well, and not in it.
    sam: UserId,
}

fn small() -> Spec {
    Spec {
        messages: 1500,
        people: 40,
        ..Spec::default()
    }
}

impl Talk {
    /// A private thread with Robin and somebody who never came here in it.
    async fn new(prefix: &str) -> Self {
        let side = Side::new(prefix, small()).await;
        side.with_keeper().await;
        let world = side.fake.world();
        let (general, people) = (world.channels[6].id, &world.people);
        let robin = linked(&side, "robin", people.id(12)).await;
        let sam = linked(&side, "sam", people.id(13)).await;
        let inside = [people.id(12), people.id(14)];
        let thread = side.fake.open_private(general, "a talk", &inside);
        let said = side.fake.say(thread, 12, "between us");
        Self {
            side,
            general,
            thread,
            said,
            robin,
            sam,
        }
    }

    fn person(&self, n: u64) -> u64 {
        self.side.fake.world().people.id(n)
    }

    async fn here(&self) -> ChannelId {
        ChannelId(self.side.id(Kind::Channel, self.thread).await)
    }

    async fn channel(&self) -> Channel {
        let id = self.here().await;
        self.side.state.store.channel(id).await.unwrap().unwrap()
    }

    async fn sees(&self, user: UserId) -> bool {
        let store = &self.side.state.store;
        store
            .has_permission(user, self.here().await, Permissions::VIEW_CHANNEL)
            .await
            .unwrap()
    }

    async fn members(&self) -> Vec<UserId> {
        let store = &self.side.state.store;
        let members = store.private_thread_members(self.here().await).await;
        members.unwrap().iter().map(|one| one.user_id).collect()
    }

    /// The account somebody has here who never came.
    async fn copy_of(&self, n: u64) -> UserId {
        sqlx::query_scalar("SELECT user_id FROM imported_people WHERE snowflake = ?")
            .bind(self.person(n) as i64)
            .fetch_one(&self.side.pool)
            .await
            .unwrap()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_private_thread_is_one_here_and_only_its_members_see_it() {
    let talk = Talk::new("import-private").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    assert!(talk.sees(talk.robin).await);
    assert!(!talk.sees(talk.sam).await);
    // Whoever manages channels sees it, as with one that was started here.
    assert!(talk.sees(side.admin).await);
    let copy = talk.copy_of(14).await;
    let mut members = talk.members().await;
    members.sort();
    let mut wanted = vec![talk.robin, copy];
    wanted.sort();
    assert_eq!(members, wanted);

    let channel = talk.channel().await;
    let parent = ChannelId(side.id(Kind::Channel, talk.general).await);
    assert_eq!(channel.private_under, Some(parent));
    let parent = side.state.store.channel(parent).await.unwrap().unwrap();
    assert_eq!(channel.category_id, parent.category_id);
    assert_eq!(side.held(talk.thread).await, [talk.said]);
    let shut = "SELECT COUNT(*) FROM channel_categories WHERE name = 'Private threads'";
    assert_eq!(side.count(shut).await, 0);
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_claims_a_person_is_in_their_private_threads() {
    let talk = Talk::new("import-private-claim").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    let store = &side.state.store;
    let kim = store.create_user("kim", "Kim").await.unwrap().id;
    assert!(!talk.sees(kim).await);
    links(side, kim, talk.person(14) as i64).await;
    assert!(talk.sees(kim).await);
    assert_eq!(talk.members().await.len(), 2);
    // And a later copy leaves it at that.
    side.copy(Options::default()).await;
    assert!(talk.sees(kim).await);
    assert_eq!(talk.members().await.len(), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_is_taken_out_on_discord_does_not_see_what_is_said_after() {
    let talk = Talk::new("import-private-out").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    let (old, new) = (talk.person(12), talk.person(13));
    side.fake
        .set_thread_members(talk.thread, &[new, talk.person(14)]);
    let after = side.fake.say(talk.thread, 14, "without Robin");
    side.copy(Options::default()).await;
    assert!(!talk.sees(talk.robin).await);
    assert!(talk.sees(talk.sam).await);
    assert_eq!(side.held(talk.thread).await, [talk.said, after]);
    side.fake.set_thread_members(talk.thread, &[old]);
    side.copy(Options::default()).await;
    assert!(talk.sees(talk.robin).await);
    assert!(!talk.sees(talk.sam).await);
    assert_eq!(talk.members().await, [talk.robin]);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_is_taken_out_here_is_not_let_in_again() {
    let talk = Talk::new("import-private-stays-out").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    let store = &side.state.store;
    let thread = talk.here().await;
    let turn = store.turn().await.unwrap();
    store.leave_thread(turn, thread, talk.robin).await.unwrap();
    side.copy(Options::default()).await;
    assert!(!talk.sees(talk.robin).await);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_takes_the_link_back_is_out_of_it_with_the_next_copy() {
    let talk = Talk::new("import-private-unlinked").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    let store = &side.state.store;
    assert!(store.unlink_account(talk.robin, "discord").await.unwrap());
    side.copy(Options::default()).await;
    assert!(!talk.sees(talk.robin).await);
    let copy = talk.copy_of(12).await;
    assert!(talk.members().await.contains(&copy));
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_new_is_copied_when_discord_does_not_say_who_is_in_it() {
    let talk = Talk::new("import-private-unread").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    side.fake
        .faults()
        .change(|plan| plan.no_member_lists = true);
    side.fake.say(talk.thread, 14, "maybe without Robin");
    let late = side
        .fake
        .open_private(talk.general, "a new talk", &[talk.person(12)]);
    let first = side.fake.say(late, 12, "hello");
    // Also when an earlier copy left it half read.
    sqlx::query("UPDATE discord_channels SET state = 'reading', before = NULL WHERE snowflake = ?")
        .bind(talk.thread as i64)
        .execute(&side.pool)
        .await
        .unwrap();
    let report = side.copy(Options::default()).await;
    assert_eq!(side.held(talk.thread).await, [talk.said]);
    assert_eq!(about(&report, "thread_members").len(), 2, "{report:?}");
    // Nobody was let into this one, so managers may have it.
    assert_eq!(side.held(late).await, [first]);
    let late = ChannelId(side.id(Kind::Channel, late).await);
    let store = &side.state.store;
    let sees = store.has_permission(talk.robin, late, Permissions::VIEW_CHANNEL);
    assert!(!sees.await.unwrap());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_locked_and_archived_one_is_so_here() {
    let talk = Talk::new("import-private-state").await;
    let side = &talk.side;
    side.fake.archive(talk.thread);
    side.fake.lock(talk.thread);
    side.copy(Options::default()).await;
    assert_eq!(side.held(talk.thread).await, [talk.said]);
    let at: Option<i64> = sqlx::query_scalar(
        "SELECT json_extract(body, '$.thread.archived_at') FROM discord_channel_extras WHERE channel_id = ?",
    )
    .bind(talk.here().await)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert!(at.is_some());
    let locked: Vec<(i64, bool)> = sqlx::query_as(
        "SELECT snowflake, json_extract(raw, '$.thread_metadata.locked') FROM discord_channels WHERE kind = 12",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    assert!(locked.iter().any(|(_, is_locked)| *is_locked));
    for (thread, is_locked) in locked {
        let id = ChannelId(side.id(Kind::Channel, thread as u64).await);
        let here = side.state.store.thread_is_locked(id).await.unwrap();
        assert_eq!(here, is_locked, "{thread}");
    }
}

/// Fills the Space with private threads until only so many places are free for copied ones.
async fn leave_places(side: &Side, places: i64) {
    let store = &side.state.store;
    let lobby = store.create_channel("lobby", "text").await.unwrap();
    for _ in 0..4000 - places {
        sqlx::query(
            "INSERT INTO channels (id, name, kind, position, created_at, private_under) VALUES (?, 'old', 'text', 0, 1, ?)",
        )
        .bind(Uuid::now_v7())
        .bind(lobby.id)
        .execute(&side.pool)
        .await
        .unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn those_without_a_place_are_named_and_come_when_there_is_one() {
    let talk = Talk::new("import-private-bound").await;
    let side = &talk.side;
    for n in 0..3 {
        let resting = side.fake.open_private(talk.general, "resting", &[]);
        side.fake.say(resting, 14, &format!("word {n}"));
        side.fake.archive(resting);
    }
    leave_places(side, 1).await;
    side.begin_agreed().await;
    assert_eq!(side.status().await.private_places, 1);
    let choices = side.imports().choices(&side.state).await.unwrap();
    let there: u64 = choices.iter().filter_map(|c| c.private_threads).sum();
    let world = side.fake.world();
    let made = world.channels.iter().filter(|c| c.kind == 12).count() as u64 + 3;
    assert_eq!(there, made + 1);
    side.start(Options::default()).await;
    let report = side.done().await.report.unwrap().differences;
    assert_eq!(side.status().await.private_places, 1);
    // The open one with the newest words has the place.
    assert!(talk.sees(talk.robin).await);
    let copied = "SELECT COUNT(*) FROM channels WHERE private_under IS NOT NULL AND name != 'old'";
    assert_eq!(side.count(copied).await, 1);
    let left = report
        .iter()
        .filter(|d| d.kind == "private_threads_left_out");
    assert_eq!(left.map(|d| d.count as u64).sum::<u64>(), made);
    assert!(!about(&report, "not_compared").is_empty());

    let gone = "DELETE FROM channels WHERE name = 'old'";
    sqlx::query(gone).execute(&side.pool).await.unwrap();
    let report = side.copy(Options::default()).await;
    assert_eq!(side.count(copied).await, made as i64 + 1);
    assert!(about(&report, "private_threads_left_out").is_empty());
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn those_that_are_not_wanted_stay_there_and_are_counted() {
    let talk = Talk::new("import-private-unwanted").await;
    let side = &talk.side;
    let options = Options {
        private_threads: false,
        ..Options::default()
    };
    let report = side.copy(options).await;
    let copied = "SELECT COUNT(*) FROM channels WHERE private_under IS NOT NULL";
    assert_eq!(side.count(copied).await, 0);
    assert!(!about(&report, "private_threads_left_out").is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn private_threads_go_with_their_server() {
    // Without members, since what they said would keep the channels it is in.
    let side = Side::new("import-private-removed", small()).await;
    side.with_keeper().await;
    let world = side.fake.world();
    let inside = [world.people.id(12), world.people.id(14)];
    let thread = side
        .fake
        .open_private(world.channels[6].id, "a talk", &inside);
    side.fake.say(thread, 12, "between us");
    side.fake.lock(thread);
    side.copy(Options::default()).await;
    let imports = side.imports();
    let name = side.status().await.guild.unwrap().1;
    let started = imports.remove(&side.state, side.admin, &name).await;
    started.unwrap();
    let is_over = async || {
        let removal = imports.removal(&side.state).await.unwrap();
        removal.is_some_and(|r| r.finished_at.is_some())
    };
    for _ in 0..6 {
        if !is_over().await {
            tokio::time::sleep(std::time::Duration::from_secs(5)).await;
        }
    }
    until(is_over).await;
    for left in [
        "SELECT COUNT(*) FROM channels WHERE private_under IS NOT NULL",
        "SELECT COUNT(*) FROM private_threads",
        "SELECT COUNT(*) FROM thread_members",
        "SELECT COUNT(*) FROM thread_locks",
        "SELECT COUNT(*) FROM discord_thread_members",
        "SELECT COUNT(*) FROM discord_channel_extras",
    ] {
        assert_eq!(side.count(left).await, 0, "{left}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_who_asked_to_be_forgotten_is_in_no_thread() {
    let talk = Talk::new("import-private-erased").await;
    let side = &talk.side;
    side.copy(Options::default()).await;
    let copy = talk.copy_of(14).await;
    let erased = import::erase(&side.state, copy).await;
    assert!(erased.unwrap());
    until(async || !talk.members().await.contains(&copy)).await;
    side.copy(Options::default()).await;
    assert_eq!(talk.members().await, [talk.robin]);
}
