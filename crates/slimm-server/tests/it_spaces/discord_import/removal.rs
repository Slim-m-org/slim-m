// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a copied server out again, and what stays because members use it.

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Options, Refusal, claimed};
use slimm_server::ids::{ChannelId, MessageId, RoleId, UserId};
use slimm_server::store::NewMessage;
use uuid::Uuid;

use super::world::{Side, linked};

fn small() -> Spec {
    Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    }
}

async fn say(side: &Side, who: UserId, channel: ChannelId, text: &str) -> MessageId {
    let id = MessageId(Uuid::now_v7());
    let message = NewMessage::plain(channel, who, id, text);
    side.state.store.send_message(message).await.unwrap();
    id
}

async fn removed(side: &Side) {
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

async fn name(side: &Side) -> String {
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
    ] {
        assert_eq!(side.count(sql).await, left, "{sql}");
    }
    let again = imports.remove(state, side.admin, "x").await;
    assert!(matches!(again, Err(Refusal::Conflict(_))));

    side.copy(Options::default()).await;
    side.assert_same().await;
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
