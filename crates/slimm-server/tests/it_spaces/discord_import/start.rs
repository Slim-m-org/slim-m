// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a copy does with the channel the Space began with, and the default for notifications
//! it takes over.

use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::ChannelId;

use super::removal::removed;
use super::world::{Side, about};

const STILL_THERE: &str =
    "SELECT COUNT(*) FROM channels c JOIN roles r ON r.created_at = c.created_at
     WHERE r.is_everyone = 1 AND c.name = 'general' AND c.deleted_at IS NULL";

fn small() -> Spec {
    Spec {
        messages: 300,
        people: 10,
        files: false,
        ..Spec::default()
    }
}

/// A Space as setting one up leaves it, and its first channel.
async fn begun(prefix: &str) -> (Side, ChannelId) {
    let side = Side::new(prefix, small()).await;
    let everyone = "DELETE FROM roles WHERE is_everyone = 1";
    sqlx::query(everyone).execute(&side.pool).await.unwrap();
    side.state
        .store
        .bootstrap_deployment(side.admin)
        .await
        .unwrap();
    let id = sqlx::query_scalar("SELECT id FROM channels")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(side.count(STILL_THERE).await, 1);
    (side, id)
}

#[tokio::test(flavor = "multi_thread")]
async fn an_unused_first_channel_makes_way_and_comes_back_with_the_removal() {
    let (side, first) = begun("import-start-unused").await;
    let report = side.copy(Options::default()).await;
    assert_eq!(side.count(STILL_THERE).await, 0);
    assert_eq!(about(&report, "starting_channel"), ["general"]);

    let imports = side.imports();
    let name = side.status().await.guild.unwrap().1;
    imports
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    removed(&side).await;
    let live = "SELECT COUNT(*) FROM channels WHERE deleted_at IS NULL";
    assert_eq!(side.count(live).await, 1);
    assert!(side.state.store.channel(first).await.unwrap().is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_first_channel_somebody_did_anything_with_stays() {
    let changes = [
        "UPDATE channels SET name = 'lobby' WHERE id = ?",
        "UPDATE channels SET topic = 'Hello' WHERE id = ?",
        "UPDATE channels SET position = 2 WHERE id = ?",
        "UPDATE channels SET category_id = NULL WHERE id = ?",
        "UPDATE channel_seq_counters SET next_seq = 2 WHERE stream = 'message' AND channel_id = ?",
        "INSERT INTO channel_overwrites (channel_id, target_type, target_id, allow, deny)
         SELECT ?, 'role', id, 0, 0 FROM roles WHERE is_everyone = 1",
        "UPDATE space_settings SET welcome_channel_id = ?",
        "INSERT INTO invites (code, created_at, channel_id) VALUES ('abc', 1, ?)",
    ];
    for (n, change) in changes.into_iter().enumerate() {
        let (side, first) = begun(&format!("import-start-used-{n}")).await;
        let done = sqlx::query(change).bind(first).execute(&side.pool).await;
        assert_eq!(done.unwrap().rows_affected(), 1, "{change}");
        let report = side.copy(Options::default()).await;
        let stays = side.state.store.channel(first).await.unwrap().is_some();
        assert!(stays, "{change}");
        assert!(about(&report, "starting_channel").is_empty(), "{change}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_first_channel_stays_when_the_copy_brings_none_for_everybody() {
    let (side, _) = begun("import-start-closed").await;
    let world = side.fake.world();
    let staff = world.channels[3].id;
    let closed = world.channels.iter().filter(|c| c.parent == Some(staff));
    let options = Options {
        channels: Some(
            closed
                .map(|c| slimm_discord::ids::Snowflake(c.id))
                .collect(),
        ),
        ..Options::default()
    };
    side.copy(options).await;
    assert_eq!(side.count(STILL_THERE).await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn copied_channels_take_the_servers_default_and_a_later_copy_leaves_them() {
    let side = Side::new("import-start-default", small()).await;
    let store = &side.state.store;
    let own = store.create_channel("lobby", "text").await.unwrap().id;
    side.copy(Options::default()).await;
    let loud = "SELECT COUNT(*) FROM channels c JOIN discord_channels d ON d.channel_id = c.id
                 WHERE c.parent_message_id IS NULL AND c.private_under IS NULL AND d.kind NOT IN (11, 12)
                   AND c.default_notification != 'mentions'";
    assert_eq!(side.count(loud).await, 0);
    let level = async |id: ChannelId| -> String {
        sqlx::query_scalar("SELECT default_notification FROM channels WHERE id = ?")
            .bind(id)
            .fetch_one(&side.pool)
            .await
            .unwrap()
    };
    assert_eq!(level(own).await, "everything");

    let copied = side.fake.world().channels[6].id;
    let copied = ChannelId(side.id(Kind::Channel, copied).await);
    sqlx::query("UPDATE channels SET default_notification = 'everything' WHERE id = ?")
        .bind(copied)
        .execute(&side.pool)
        .await
        .unwrap();
    side.copy(Options::default()).await;
    assert_eq!(level(copied).await, "everything", "changed here since");
}
