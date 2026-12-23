// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A `voice_kick` line keeps the room's name, which names its owner; deleting the
//! owner neutralizes the lines that can only mean one of their rooms.

use crate::support;

use slimm_server::store::Store;

#[tokio::test]
async fn deleting_an_owner_renames_only_the_kick_lines_that_can_only_mean_their_room() {
    let (path, _guard) = support::TestDbGuard::new("slimm-anon-room-name");
    let config = slimm_server::config::Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..slimm_server::config::Config::default()
    };
    let pool = slimm_server::db::connect(&config)
        .await
        .expect("connect + migrate");
    let store = Store::new(pool.clone());
    let admin = store
        .create_account("root", "Root", "not-a-real-hash")
        .await
        .unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    let ben = store
        .create_account("ben", "Ben", "not-a-real-hash")
        .await
        .unwrap();
    let cy = store
        .create_account("cy", "Cy", "not-a-real-hash")
        .await
        .unwrap();
    let lobby = store.create_channel("lobby", "voice").await.unwrap();
    let second = store.create_channel("second lobby", "voice").await.unwrap();
    let third = store.create_channel("third lobby", "voice").await.unwrap();
    store.create_channel("Dee's room", "voice").await.unwrap();
    for (lobby, owner, name) in [
        (&lobby, ben.id, "Ben's room"),
        (&second, ben.id, "Dee's room"),
        (&third, ben.id, "Study group"),
        (&lobby, cy.id, "Cy's room"),
    ] {
        store.open_voice_room(lobby, owner, name).await.unwrap();
    }
    for name in [
        "Ben's room",
        "Dee's room",
        "Study group",
        "Cy's room",
        "Ben's room 2",
    ] {
        store
            .record_voice_kick(admin.id, cy.id, Some(name))
            .await
            .unwrap();
    }
    // Older than every room, so it cannot mean one of them.
    sqlx::query(
        "INSERT INTO moderation_audit_log (subject_id, action, reason, created_at)
         VALUES (?, 'voice_kick', 'Ben''s room', 1)",
    )
    .bind(cy.id)
    .execute(&pool)
    .await
    .unwrap();
    store
        .set_member_timeout(cy.id, i64::MAX, Some("Ben's room"), admin.id)
        .await
        .unwrap();

    store.delete_account(ben.id).await.unwrap();

    let reasons: Vec<String> =
        sqlx::query_scalar("SELECT reason FROM moderation_audit_log ORDER BY id")
            .fetch_all(&pool)
            .await
            .unwrap();
    assert_eq!(
        reasons,
        [
            "Voice room",
            "Dee's room",
            "Study group",
            "Cy's room",
            "Ben's room 2",
            "Ben's room",
            "Ben's room",
        ]
    );
}

/// Two people both called Sam had a "Sam's room" each, the first from 100 to 200 and the second
/// from 300 to 400. Deletes one of them and returns the lines logged at 150, 250 and 350.
async fn kicks_after_deleting_a_sam(which: usize) -> Vec<String> {
    let (path, _guard) = support::TestDbGuard::new("slimm-anon-two-rooms");
    let config = slimm_server::config::Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..slimm_server::config::Config::default()
    };
    let pool = slimm_server::db::connect(&config)
        .await
        .expect("connect + migrate");
    let store = Store::new(pool.clone());
    let admin = store
        .create_account("root", "Root", "not-a-real-hash")
        .await
        .unwrap();
    store.bootstrap_deployment(admin.id).await.unwrap();
    let lobby = store.create_channel("lobby", "voice").await.unwrap();
    let mut sams = Vec::new();
    for (username, created, deleted) in [("sam1", 100, 200), ("sam2", 300, 400)] {
        let sam = store
            .create_account(username, "Sam", "not-a-real-hash")
            .await
            .unwrap();
        let (room, _) = store
            .open_voice_room(&lobby, sam.id, "Sam's room")
            .await
            .unwrap();
        sqlx::query("UPDATE channels SET created_at = ?, deleted_at = ? WHERE id = ?")
            .bind(created)
            .bind(deleted)
            .bind(room.id)
            .execute(&pool)
            .await
            .unwrap();
        sams.push(sam.id);
    }
    for at in [150, 250, 350] {
        sqlx::query(
            "INSERT INTO moderation_audit_log (subject_id, action, reason, created_at)
             VALUES (?, 'voice_kick', 'Sam''s room', ?)",
        )
        .bind(admin.id)
        .bind(at)
        .execute(&pool)
        .await
        .unwrap();
    }

    store.delete_account(sams[which]).await.unwrap();

    sqlx::query_scalar("SELECT reason FROM moderation_audit_log ORDER BY created_at")
        .fetch_all(&pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_closed_room_only_claims_the_lines_written_while_it_existed() {
    assert_eq!(
        kicks_after_deleting_a_sam(0).await,
        ["Voice room", "Sam's room", "Sam's room"]
    );
    assert_eq!(
        kicks_after_deleting_a_sam(1).await,
        ["Sam's room", "Sam's room", "Voice room"]
    );
}
