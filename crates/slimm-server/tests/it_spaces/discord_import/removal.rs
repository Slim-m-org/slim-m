// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a copied server out again, and what stays because members use it.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Imports, Options, Refusal, claimed};
use slimm_server::ids::{ChannelId, MessageId, RoleId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{ChannelGone, NewMessage, NewPrivateThread, SendError};
use uuid::Uuid;

use super::world::{Side, about, config, discord, linked};

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

pub async fn say(side: &Side, who: UserId, channel: ChannelId, text: &str) -> MessageId {
    let id = MessageId(Uuid::now_v7());
    let message = NewMessage::plain(channel, who, id, text);
    side.state.store.send_message(message).await.unwrap();
    id
}

pub async fn removed(side: &Side) {
    let began = std::time::Instant::now();
    let imports = side.imports();
    while imports
        .removal(&side.state)
        .await
        .unwrap()
        .is_none_or(|r| r.finished_at.is_none())
    {
        assert!(began.elapsed().as_secs() < 60, "still removing");
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
}

pub async fn name(side: &Side) -> String {
    side.status().await.guild.unwrap().1
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_of_a_copy_nobody_used_is_left() {
    let side = Side::new("import-removed", small()).await;
    side.with_keeper().await;
    let store = &side.state.store;
    store.create_channel("lobby", "text").await.unwrap();
    side.copy(Options::default()).await;
    let (imports, state) = (side.imports(), &side.state);
    // A copy that was stopped while it caught up leaves its list behind.
    sqlx::query("INSERT INTO discord_caught_up SELECT snowflake, 1 FROM discord_channels")
        .execute(&side.pool)
        .await
        .unwrap();
    let wrong = imports.remove(state, side.admin, "another name").await;
    assert!(matches!(wrong, Err(Refusal::Conflict(_))));
    imports
        .remove(state, side.admin, &name(&side).await)
        .await
        .unwrap();
    removed(&side).await;
    for (left, sql) in [
        (1, "SELECT COUNT(*) FROM channels"),
        // The two every new Space begins with.
        (2, "SELECT COUNT(*) FROM channel_categories"),
        (0, "SELECT COUNT(*) FROM messages"),
        (1, "SELECT COUNT(*) FROM users"),
        (2, "SELECT COUNT(*) FROM roles"),
        (0, "SELECT COUNT(*) FROM custom_emoji"),
        (0, "SELECT COUNT(*) FROM message_attachments"),
        (0, "SELECT COUNT(*) FROM discord_channels"),
        (0, "SELECT COUNT(*) FROM discord_objects"),
        // The Space keeps the number that bots were told.
        (1, "SELECT COUNT(*) FROM discord_id_overrides"),
        (0, "SELECT COUNT(*) FROM discord_imports"),
        (0, "SELECT COUNT(*) FROM discord_count_offsets"),
        (0, "SELECT COUNT(*) FROM discord_caught_up"),
    ] {
        assert_eq!(side.count(sql).await, left, "{sql}");
    }
    let again = imports.remove(state, side.admin, "x").await;
    assert!(matches!(again, Err(Refusal::Conflict(_))));

    side.copy(Options::default()).await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_message_whose_id_is_in_use_is_passed_over_and_named() {
    let side = Side::new("import-id-taken", small()).await;
    side.with_keeper().await;
    let store = &side.state.store;
    let lobby = store.create_channel("lobby", "text").await.unwrap().id;
    side.copy(Options::default()).await;
    let general = &side.fake.world().channels[6];
    // Somebody answered it, and the answer must not lead to what has its id then.
    let (id, answer): (Uuid, Uuid) = sqlx::query_as(
        "SELECT reply_to_id, id FROM messages WHERE channel_id = ? AND reply_to_id IS NOT NULL LIMIT 1",
    )
    .bind(side.id(Kind::Channel, general.id).await)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    let number = Snowflake::from_uuid(id).unwrap().0;
    let id = MessageId(id);
    let mut expected = side.expected(general);
    expected.retain(|one| *one != number);
    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &name(&side).await)
        .await
        .unwrap();
    removed(&side).await;
    let everyone = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    let (none, view) = (Permissions::NONE, Permissions::VIEW_CHANNEL);
    store
        .set_role_overwrite(lobby, everyone, none, view)
        .await
        .unwrap();
    let message = NewMessage::plain(lobby, side.admin, id, "said here");
    store.send_message(message).await.unwrap();

    // The second one compares every message with what is here.
    for check in [Check::Counts, Check::Full] {
        let options = Options {
            check,
            ..Options::default()
        };
        let report = side.copy(options).await;
        assert_eq!(side.held(general.id).await, expected, "{check:?}");
        let taken: Vec<_> = report.iter().filter(|d| d.kind == "id_taken").collect();
        assert_eq!(taken.len(), 1, "{report:?}");
        assert_eq!((taken[0].subject.as_str(), taken[0].count), ("general", 1));
        assert!(taken[0].detail.ends_with(&format!(": {number}")));
        for kind in ["lost", "no_room", "count", "repaired", "many_gone"] {
            assert!(about(&report, kind).is_empty(), "{kind} {report:?}");
        }
        let (parent, kept): (Option<Uuid>, String) = sqlx::query_as(
            "SELECT m.reply_to_id, e.body ->> 'reply_to' FROM messages m
               JOIN imported_message_extras e ON e.message_id = m.id WHERE m.id = ?",
        )
        .bind(answer)
        .fetch_one(&side.pool)
        .await
        .unwrap();
        assert_eq!((parent, kept), (None, number.to_string()));
    }
    let (channel, text): (Uuid, String) =
        sqlx::query_as("SELECT channel_id, content FROM messages WHERE id = ?")
            .bind(id)
            .fetch_one(&side.pool)
            .await
            .unwrap();
    assert_eq!((channel, text.as_str()), (lobby.0, "said here"));
}

#[tokio::test(flavor = "multi_thread")]
async fn what_members_said_and_claimed_stays() {
    let side = Side::new("import-removed-used", small()).await;
    side.with_keeper().await;
    let store = &side.state.store;
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    side.copy(Options::default()).await;
    let world = side.fake.world();
    let (general, off_topic) = (&world.channels[6], &world.channels[7]);
    let here = ChannelId(side.id(Kind::Channel, general.id).await);
    let mine = say(&side, robin, here, "said here").await;
    // Hanging a thread off a copied message keeps that message in place, without its words.
    let on = MessageId(side.id(Kind::Message, side.expected(general)[30]).await);
    let thread = store
        .open_thread(here, on)
        .await
        .map_err(|_| "no thread")
        .unwrap()
        .channel
        .id;
    let discord = world.people.id(12);
    let sam = linked(&side, "sam", discord).await;
    claimed(&side.state, sam, &discord.to_string())
        .await
        .unwrap();
    let role = RoleId(side.id(Kind::Role, world.roles[7]).await);
    store.assign_role(robin, role).await.unwrap();
    slimm_server::discord::import::sweep(&side.state)
        .await
        .unwrap();
    let of_sam = side
        .count("SELECT COUNT(*) FROM messages m JOIN users u ON u.id = m.author_id WHERE u.username = 'sam'")
        .await;
    assert!(of_sam > 0);

    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &name(&side).await)
        .await
        .unwrap();
    removed(&side).await;
    let left: Vec<(Option<Uuid>, String)> = sqlx::query_as(
        "SELECT author_id, content FROM messages WHERE deleted_at IS NULL AND id != ? ORDER BY seq",
    )
    .bind(mine)
    .fetch_all(&side.pool)
    .await
    .unwrap();
    let (words, blank): (Vec<_>, Vec<_>) = left.into_iter().partition(|(who, _)| who.is_some());
    assert_eq!(words.len() as i64, of_sam);
    assert!(words.iter().all(|(who, _)| *who == Some(sam.0)));
    assert!(
        blank.iter().all(|(_, text)| text.is_empty()) && !blank.is_empty(),
        "{blank:?}"
    );
    assert!(store.channel(here).await.unwrap().is_some());
    assert!(store.channel(thread).await.unwrap().is_some());
    assert_eq!(store.members_with_role(role).await.unwrap(), [robin]);
    let done = imports.removal(&side.state).await.unwrap().unwrap().done;
    assert!(done.kept.contains(&"#general".to_owned()), "{done:?}");
    assert_eq!(
        done.roles_kept as usize,
        done.kept.iter().filter(|n| n.starts_with('@')).count()
    );

    // Another copy puts everything back between what stayed.
    side.copy(Options::default()).await;
    side.assert_same().await;
    let last = side.held(general.id).await.last().copied();
    assert_eq!(last, side.expected(general).last().copied());
    assert_eq!(side.held(off_topic.id).await, side.expected(off_topic));
    let text: String = sqlx::query_scalar("SELECT content FROM messages WHERE id = ?")
        .bind(mine)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(text, "said here");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removal_goes_on_after_a_restart_and_no_copy_begins_meanwhile() {
    let side = Side::new("import-removed-restart", small()).await;
    side.with_keeper().await;
    let store = &side.state.store;
    store.create_channel("lobby", "text").await.unwrap();
    side.copy(Options::default()).await;
    // As the process leaves it that dies right after the first step.
    sqlx::query(
        "INSERT INTO discord_removals (id, guild_id, guild_name, started_at) SELECT 1, guild_id, guild_name, 1 FROM discord_imports",
    )
    .execute(&side.pool)
    .await
    .unwrap();
    let begun = side
        .imports()
        .begin(
            &side.state,
            side.admin,
            slimm_fake_discord::rest::TOKEN,
            ("https://space.example", None),
        )
        .await;
    assert!(matches!(begun, Err(Refusal::Conflict(_))));
    slimm_server::discord::import::spawn_resume(side.state.clone());
    removed(&side).await;
    assert_eq!(side.count("SELECT COUNT(*) FROM messages").await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn taking_one_server_out_leaves_another_alone() {
    let mut side = Side::new("import-removed-one", small()).await;
    side.with_keeper().await;
    side.copy(Options::default()).await;
    let tables = [
        "SELECT COUNT(*) FROM roles",
        "SELECT COUNT(*) FROM custom_emoji",
        "SELECT COUNT(*) FROM messages WHERE deleted_at IS NULL",
        "SELECT COUNT(*) FROM users",
        "SELECT COUNT(*) FROM imported_people",
        "SELECT COUNT(*) FROM channels WHERE deleted_at IS NULL",
        "SELECT COUNT(*) FROM channel_categories WHERE deleted_at IS NULL",
        "SELECT COUNT(*) FROM channel_overwrites",
        "SELECT COUNT(*) FROM imported_reactions",
        "SELECT COUNT(*) FROM discord_objects",
        "SELECT COUNT(*) FROM discord_members",
    ];
    // Somebody of the first server who has not written a word of what is here.
    let quiet = side.id(Kind::User, side.fake.world().people.id(12)).await;
    let other = side.id(Kind::User, side.fake.world().people.id(13)).await;
    let moved = sqlx::query("UPDATE messages SET author_id = ? WHERE author_id = ?")
        .bind(other)
        .bind(quiet)
        .execute(&side.pool)
        .await
        .unwrap();
    assert!(moved.rows_affected() > 0);
    let mut before = Vec::new();
    for sql in tables {
        before.push(side.count(sql).await);
    }
    let spec = Spec {
        seed: 77,
        messages: 600,
        people: 20,
        ..Spec::default()
    };
    let (base, fake) = discord(spec).await;
    let first = std::mem::replace(&mut side.fake, fake);
    side.state.discord_imports = Imports::with(config(&base));
    side.copy(Options::default()).await;
    assert!(side.count(tables[0]).await > before[0]);
    side.imports()
        .remove(&side.state, side.admin, &name(&side).await)
        .await
        .unwrap();
    removed(&side).await;
    for (sql, was) in tables.into_iter().zip(before) {
        assert_eq!(side.count(sql).await, was, "{sql}");
    }
    side.fake = first;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn words_of_a_member_whose_account_is_gone_stay() {
    let side = Side::new("import-removed-nobody", small()).await;
    side.with_keeper().await;
    let store = &side.state.store;
    store.create_channel("lobby", "text").await.unwrap();
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    side.copy(Options::default()).await;
    let off_topic = side.fake.world().channels[7].id;
    let here = ChannelId(side.id(Kind::Channel, off_topic).await);
    let mine = say(&side, robin, here, "written here").await;
    store.delete_account(robin).await.unwrap();
    side.imports()
        .remove(&side.state, side.admin, &name(&side).await)
        .await
        .unwrap();
    removed(&side).await;
    let left: Vec<(MessageId, String)> =
        sqlx::query_as("SELECT id, content FROM messages WHERE deleted_at IS NULL")
            .fetch_all(&side.pool)
            .await
            .unwrap();
    assert_eq!(left, [(mine, "written here".to_owned())]);
}

#[tokio::test(flavor = "multi_thread")]
async fn words_claimed_right_before_a_removal_stay() {
    let side = Side::new("import-removed-claim", small()).await;
    side.with_keeper().await;
    side.copy(Options::default()).await;
    let discord = side.fake.world().people.id(12);
    let sam = linked(&side, "sam", discord).await;
    claimed(&side.state, sam, &discord.to_string())
        .await
        .unwrap();
    slimm_server::discord::import::sweep(&side.state)
        .await
        .unwrap();
    // As the process leaves them that dies before the first one has moved.
    let moved = sqlx::query(
        "UPDATE messages SET author_id = (SELECT imported_id FROM imported_people_claims WHERE user_id = ?1)
          WHERE author_id = ?1",
    )
    .bind(sam)
    .execute(&side.pool)
    .await
    .unwrap()
    .rows_affected();
    assert!(moved > 0);
    side.imports()
        .remove(&side.state, side.admin, &name(&side).await)
        .await
        .unwrap();
    removed(&side).await;
    let left: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM messages WHERE author_id = ? AND deleted_at IS NULL",
    )
    .bind(sam)
    .fetch_one(&side.pool)
    .await
    .unwrap();
    assert_eq!(left as u64, moved);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_private_thread_of_members_keeps_the_channel_it_is_under() {
    let side = Side::new("import-removed-private", small()).await;
    side.with_keeper().await;
    let store = &side.state.store;
    store.create_channel("lobby", "text").await.unwrap();
    let robin = store.create_user("robin", "Robin").await.unwrap().id;
    side.copy(Options::default()).await;
    let under = ChannelId(
        side.id(Kind::Channel, side.fake.world().channels[7].id)
            .await,
    );
    let thread = ChannelId(Uuid::now_v7());
    let new = NewPrivateThread {
        id: thread,
        under,
        name: "ours",
        slow_mode_seconds: 0,
        by: robin,
        invitable: true,
    };
    let turn = store.turn().await.unwrap();
    store.start_private_thread(turn, new).await.unwrap();
    let mine = say(&side, robin, thread, "between us").await;
    let name = name(&side).await;
    let removing = side.imports().remove(&side.state, side.admin, &name);
    removing.await.unwrap();
    removed(&side).await;
    for id in [under, thread] {
        assert!(store.channel(id).await.unwrap().is_some());
    }
    assert!(store.message(mine).await.unwrap().is_some());
    let removal = side.imports().removal(&side.state).await.unwrap();
    assert_eq!(removal.unwrap().done.kept, ["#off-topic"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_something_else_still_names_does_not_hold_the_removal_up() {
    let side = Side::new("import-removed-named", small()).await;
    side.with_keeper().await;
    side.state
        .store
        .create_channel("lobby", "text")
        .await
        .unwrap();
    side.copy(Options::default()).await;
    // As a table does that came after the removal was written.
    for sql in [
        "CREATE TABLE names (person BLOB REFERENCES users(id), channel BLOB REFERENCES channels(id))",
        "INSERT INTO names (person) SELECT user_id FROM imported_people LIMIT 1 OFFSET 5",
        "INSERT INTO names (channel) SELECT channel_id FROM discord_channels WHERE kind = 0 LIMIT 1 OFFSET 2",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    let name = name(&side).await;
    let removing = side.imports().remove(&side.state, side.admin, &name);
    removing.await.unwrap();
    removed(&side).await;
    for (left, sql) in [
        (1, "SELECT COUNT(*) FROM channels WHERE deleted_at IS NULL"),
        (2, "SELECT COUNT(*) FROM channels"),
        (0, "SELECT COUNT(*) FROM messages"),
        (1, "SELECT COUNT(*) FROM imported_people"),
    ] {
        assert_eq!(side.count(sql).await, left, "{sql}");
    }
    side.copy(Options::default()).await;
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_stored_in_a_channel_that_was_deleted_a_moment_ago() {
    let side = Side::new("import-removed-late-word", small()).await;
    let store = &side.state.store;
    store.create_channel("hall", "text").await.unwrap();
    let channel = store.create_channel("lobby", "text").await.unwrap().id;
    say(&side, side.admin, channel, "in time").await;
    assert!(store.delete_channel(channel).await.unwrap());
    // The right to write was checked before that.
    let late = NewMessage::plain(channel, side.admin, MessageId(Uuid::now_v7()), "too late");
    let Err(SendError::Internal(why)) = store.send_message(late).await else {
        panic!("it was accepted");
    };
    assert!(why.is::<ChannelGone>(), "{why}");
    assert_eq!(side.count("SELECT COUNT(*) FROM messages").await, 1);
}
