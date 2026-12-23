// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server around the messages: channels, roles, rules, people, emoji and pictures.

use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Options};
use slimm_server::ids::ChannelId;
use slimm_server::permissions::Permissions;

use super::world::Side;

fn small() -> Spec {
    Spec {
        messages: 1200,
        people: 60,
        ..Spec::default()
    }
}

async fn copied(prefix: &str, options: Options) -> Side {
    let side = Side::new(prefix, small()).await;
    side.begin_agreed().await;
    side.start(options).await;
    side.done().await;
    side
}

#[tokio::test(flavor = "multi_thread")]
async fn channels_roles_and_rules_are_laid_out_as_on_discord() {
    let side = copied("import-space", Options::default()).await;
    let key = side.key().await;
    let store = &side.state.store;
    let world = side.fake.world();
    let here = |id: u64| ChannelId(Snowflake(id).imported_uuid(Kind::Channel, &key));

    let shown: Vec<String> = sqlx::query_scalar(
        "SELECT c.name FROM channels c LEFT JOIN channel_categories g ON g.id = c.category_id
          WHERE c.parent_message_id IS NULL AND c.deleted_at IS NULL AND (g.name IS NULL OR g.name != 'Private threads')
          ORDER BY g.position IS NOT NULL, g.position, c.position",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    let mut there: Vec<_> = world
        .channels
        .iter()
        .filter(|c| !c.is_thread() && !matches!(c.kind, 4 | 14))
        .collect();
    let place = |id: Option<u64>| {
        let category = id.and_then(|id| world.channel(id));
        category.map_or((0, 0), |c| (1, c.position))
    };
    there.sort_by_key(|c| (place(c.parent), matches!(c.kind, 2 | 13), c.position, c.id));
    let there: Vec<_> = there
        .iter()
        .map(|c| c.name.chars().take(64).collect::<String>())
        .collect();
    assert_eq!(shown, there);

    // A topic names channels by the ids they have here.
    let general = world.channels[6].id;
    let topic = store.channel(here(general)).await.unwrap().unwrap().topic;
    let expected = format!("All about general <#{}>", here(general));
    assert_eq!(topic.as_deref(), Some(expected.as_str()));

    // A stranger sees what Discord's everyone sees, and staff rooms stay shut.
    let stranger = store.create_user("stranger", "Stranger").await.unwrap().id;
    let sees = async |id: u64| {
        let rights = store
            .permissions_in_channel(stranger, here(id))
            .await
            .unwrap();
        (
            rights.contains(Permissions::VIEW_CHANNEL),
            rights.contains(Permissions::SEND_MESSAGES),
        )
    };
    assert_eq!(sees(world.channels[6].id).await, (true, true));
    assert_eq!(sees(world.channels[4].id).await, (true, false));
    assert!(!sees(world.channels[19].id).await.0);
    for thread in world.threads().filter(|t| t.kind == 12) {
        assert!(!sees(thread.id).await.0, "{}", thread.name);
    }

    let roles: Vec<(String, bool)> = sqlx::query_as(
        "SELECT name, hoist != 0 FROM roles WHERE is_everyone = 0 ORDER BY position DESC",
    )
    .fetch_all(&side.pool)
    .await
    .unwrap();
    assert_eq!(roles.len(), world.roles.len());
    assert_eq!(roles[0], ("Admin".to_owned(), true));
    assert_eq!(
        side.count("SELECT COUNT(*) FROM roles WHERE is_everyone = 1 AND permissions & 1 = 1")
            .await,
        0
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn imported_people_cannot_sign_in_and_are_counted_nowhere() {
    let side = copied("import-people", Options::default()).await;
    let store = &side.state.store;
    assert!(side.count("SELECT COUNT(*) FROM imported_people").await > 30);
    let can_sign_in = "SELECT COUNT(*) FROM users u JOIN imported_people p ON p.user_id = u.id
         WHERE u.password_hash IS NOT NULL OR EXISTS (SELECT 1 FROM sessions s WHERE s.user_id = u.id)
            OR EXISTS (SELECT 1 FROM member_roles r WHERE r.user_id = u.id)";
    assert_eq!(side.count(can_sign_in).await, 0);
    let members = store.list_members(None, 200).await.unwrap();
    assert_eq!(members.len(), 1, "only the admin is a member");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_hole_and_a_leftover_are_put_right_by_a_full_check() {
    let side = copied("import-repair", Options::default()).await;
    // Two neighbours and one far from them go missing here; one is deleted there.
    sqlx::query(
        "DELETE FROM messages WHERE id IN (SELECT m.id FROM messages m JOIN discord_channels d ON d.channel_id = m.channel_id
          WHERE d.name = 'general' AND d.kind = 0 AND NOT EXISTS (SELECT 1 FROM channels c WHERE c.parent_message_id = m.id)
          ORDER BY m.seq LIMIT 3 OFFSET 40)",
    )
    .execute(&side.pool)
    .await
    .unwrap();
    let general = &side.fake.world().channels[6];
    side.fake.delete(general.id, side.expected(general)[20]);
    side.begin_agreed().await;
    side.start(Options {
        check: Check::Full,
        ..Options::default()
    })
    .await;
    let report = side.done().await.report.unwrap();
    side.assert_same().await;
    assert!(
        report.differences.iter().any(|d| d.kind == "repaired"),
        "{:?}",
        report.differences
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_channel_the_bot_may_not_read_and_lost_files_are_named_in_the_report() {
    let side = Side::new("import-forbidden", small()).await;
    side.begin_agreed().await;
    let shut = side.fake.world().channels[4].id;
    side.fake.faults().change(|plan| {
        plan.forbidden.insert(shut);
        plan.no_search = true;
    });
    side.start(Options::default()).await;
    let report = side.done().await.report.unwrap();
    assert!(
        report
            .differences
            .iter()
            .any(|d| d.kind == "no_access" && d.subject == "rules"),
        "{:?}",
        report.differences
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_revoked_token_ends_the_copy_and_says_so() {
    let side = Side::new("import-revoked", small()).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 50).await;
    side.fake.faults().change(|plan| plan.token_revoked = true);
    let status = side.until(|s| s.state == "failed").await;
    assert!(status.problem.unwrap().contains("token"));
}
