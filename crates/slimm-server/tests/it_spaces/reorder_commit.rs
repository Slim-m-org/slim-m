// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A reorder reads the list it announces before it commits, so an order never lands that nobody
//! is told about: when that read fails, nothing has moved.

use slimm_server::permissions::Permissions;
use slimm_server::store::{CategoryOrderGroup, ChannelOrderGroup, ReorderCategoriesError};
use sqlx::SqlitePool;

use crate::support;

/// Makes the full read of `table`'s row `name` fail, while ids and positions still read.
async fn make_unreadable(pool: &SqlitePool, table: &str, name: &str) {
    let sql = format!("UPDATE {table} SET name = CAST(x'ff' AS TEXT) WHERE name = ?");
    let changed = sqlx::query(sqlx::AssertSqlSafe(sql))
        .bind(name)
        .execute(pool)
        .await
        .unwrap();
    assert_eq!(changed.rows_affected(), 1);
}

async fn positions(pool: &SqlitePool, table: &str) -> Vec<(Vec<u8>, i64)> {
    let sql = format!("SELECT id, position FROM {table} ORDER BY id");
    sqlx::query_as(sqlx::AssertSqlSafe(sql))
        .fetch_all(pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn a_channel_order_whose_list_cannot_be_read_does_not_land() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-reorder-channels-commit").await;
    let first = store.create_channel("first", "text").await.unwrap().id;
    let second = store.create_channel("second", "text").await.unwrap().id;
    make_unreadable(&pool, "channels", "first").await;
    let before = positions(&pool, "channels").await;

    let flat = store.reorder_channels_flat(&[second, first]).await;
    assert!(flat.is_err());
    assert_eq!(positions(&pool, "channels").await, before, "flat");

    let group = ChannelOrderGroup {
        category_id: None,
        channel_ids: vec![second, first],
    };
    assert!(store.reorder_channels(&[group]).await.is_err());
    assert_eq!(positions(&pool, "channels").await, before, "grouped");
}

#[tokio::test]
async fn a_role_order_whose_list_cannot_be_read_does_not_land() {
    let (store, pool, _guard) = support::new_store_with_pool("slimm-reorder-roles-commit").await;
    let view = Permissions::VIEW_CHANNEL;
    let first = store.create_role("first", view, false).await.unwrap();
    let second = store.create_role("second", view, false).await.unwrap();
    store.reorder_roles(&[first, second]).await.unwrap();
    make_unreadable(&pool, "roles", "first").await;
    let before = positions(&pool, "roles").await;

    assert!(store.reorder_roles(&[second, first]).await.is_err());
    assert_eq!(positions(&pool, "roles").await, before);
}

#[tokio::test]
async fn a_category_order_whose_list_cannot_be_read_does_not_land() {
    let (store, pool, _guard) =
        support::new_store_with_pool("slimm-reorder-categories-commit").await;
    store.create_category("first").await.unwrap();
    let mut category_ids: Vec<_> = store
        .list_categories()
        .await
        .unwrap()
        .iter()
        .map(|category| category.id)
        .collect();
    category_ids.reverse();
    make_unreadable(&pool, "channel_categories", "first").await;
    let before = positions(&pool, "channel_categories").await;

    let group = CategoryOrderGroup {
        parent_id: None,
        category_ids,
    };
    let refused = store.reorder_categories(&[group]).await;
    assert!(matches!(refused, Err(ReorderCategoriesError::Internal(_))));
    assert_eq!(positions(&pool, "channel_categories").await, before);
}
