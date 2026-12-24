// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where copied roles come to stand among the roles that were here before.

use axum::http::StatusCode;
use serde_json::json;
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::ids::{RoleId, UserId};
use slimm_server::permissions::Permissions;

use super::api::ask;
use super::world::Side;

async fn token(side: &Side) -> String {
    let session = side.state.store.open_session(side.admin, "cli").await;
    session.unwrap().access_token
}

async fn add_bot(side: &Side, token: &str, name: &str, rights: Permissions) -> StatusCode {
    let bot = json!({ "username": name, "permissions": rights.bits() });
    ask(side, token, ("POST", "/bots"), bot).await.0
}

/// The names of all roles but everyone's, the highest first.
async fn order(side: &Side) -> Vec<String> {
    let roles = side.state.store.list_roles().await.unwrap();
    let own = roles.into_iter().filter(|role| !role.is_everyone);
    own.map(|role| role.name).collect()
}

/// Somebody signed in whose one role is an administrator's that was copied.
async fn copied_admin(side: &Side) -> String {
    let store = &side.state.store;
    let mut admin = None;
    for role in &side.fake.world().roles {
        let id = side.id(Kind::Role, *role).await;
        let is_admin = "SELECT id FROM roles WHERE id = ? AND permissions & 1";
        let found: Option<RoleId> = sqlx::query_scalar(is_admin)
            .bind(id)
            .fetch_optional(&side.pool)
            .await
            .unwrap();
        admin = admin.or(found);
    }
    let member = store.create_user("robin", "Robin").await.unwrap().id;
    store.assign_role(member, admin.unwrap()).await.unwrap();
    store
        .open_session(member, "cli")
        .await
        .unwrap()
        .access_token
}

/// A Space with two roles and a bot that has a role of its own.
async fn with_a_bot(prefix: &str) -> Side {
    let spec = Spec {
        messages: 300,
        people: 20,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    let view = Permissions::VIEW_CHANNEL;
    let second = side.state.store.create_role("second", view, false).await;
    second.unwrap();
    let made = add_bot(&side, &token(&side).await, "helper", view).await;
    assert_eq!(made, StatusCode::CREATED);
    assert_eq!(order(&side).await, ["keeper", "second", "Bots", "helper"]);
    side
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copied_administrator_adds_a_bot_where_one_was_before() {
    let side = with_a_bot("import-roles-bots").await;
    side.copy(Options::default()).await;
    let roles = order(&side).await;
    assert_eq!(roles[..3], ["keeper", "second", "helper"]);
    assert_eq!(roles.last().unwrap(), "Bots");
    assert!(roles.len() > 10);

    let store = &side.state.store;
    let admin = copied_admin(&side).await;
    let made = add_bot(&side, &admin, "robot", Permissions::NONE).await;
    assert_eq!(made, StatusCode::CREATED);

    // Put above the copied ones by hand, it stays there when Discord has a new role.
    let mut roles = store.list_roles().await.unwrap();
    roles.retain(|role| !role.is_everyone);
    let bots = roles.pop().unwrap();
    assert!(bots.is_bots_role);
    roles.insert(2, bots);
    let ids: Vec<RoleId> = roles.iter().map(|role| role.id).collect();
    store.reorder_roles(&ids).await.unwrap();
    // As if this one had not been on Discord before.
    let new = side.fake.world().roles[5];
    let id = side.id(Kind::Role, new).await;
    let role = sqlx::query("DELETE FROM roles WHERE id = ?").bind(id);
    role.execute(&side.pool).await.unwrap();
    let known = "DELETE FROM discord_objects WHERE kind = 'role_here' AND snowflake = ?";
    let known = sqlx::query(known).bind(new as i64);
    known.execute(&side.pool).await.unwrap();
    let before = order(&side).await;
    side.copy(Options::default()).await;
    let after = order(&side).await;
    assert_eq!(after.len(), before.len() + 1, "one is new");
    assert_eq!(after[..before.len()], before);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_role_made_after_a_copy_leaves_the_copied_order_alone() {
    let side = with_a_bot("import-roles-after").await;
    side.copy(Options::default()).await;
    let mut expected = order(&side).await;
    let view = Permissions::VIEW_CHANNEL;
    let store = &side.state.store;
    store.create_role("later", view, false).await.unwrap();
    expected.insert(expected.len() - 1, "later".to_owned());
    assert_eq!(order(&side).await, expected);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_bots_role_that_was_put_higher_by_hand_stays_there() {
    let side = with_a_bot("import-roles-by-hand").await;
    let store = &side.state.store;
    let mut roles = store.list_roles().await.unwrap();
    roles.retain(|role| !role.is_everyone);
    roles.swap(1, 2);
    let ids: Vec<RoleId> = roles.iter().map(|role| role.id).collect();
    store.reorder_roles(&ids).await.unwrap();
    side.copy(Options::default()).await;
    assert_eq!(
        order(&side).await[..4],
        ["keeper", "Bots", "second", "helper"]
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_role_of_its_own_keeps_a_bot_above_copied_administrators() {
    let side = with_a_bot("import-roles-own").await;
    let made = add_bot(&side, &token(&side).await, "plain", Permissions::NONE).await;
    assert_eq!(made, StatusCode::CREATED);
    side.copy(Options::default()).await;
    let admin = copied_admin(&side).await;
    for (name, renewed, revoked) in [
        ("helper", StatusCode::FORBIDDEN, StatusCode::FORBIDDEN),
        ("plain", StatusCode::OK, StatusCode::NO_CONTENT),
    ] {
        let bot = sqlx::query_scalar("SELECT id FROM users WHERE username = ?").bind(name);
        let bot: UserId = bot.fetch_one(&side.pool).await.unwrap();
        for (what, expected) in [("token", renewed), ("revoke", revoked)] {
            let path = format!("/bots/{bot}/{what}");
            let (status, said) = ask(&side, &admin, ("POST", &path), json!({})).await;
            assert_eq!(status, expected, "{name} {what}: {said}");
        }
    }
}
