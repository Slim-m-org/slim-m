// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bundled SQLite is built without memory statistics, which otherwise
//! take one process-wide mutex on every allocation and made the server slower
//! on 16 cores than on 8 (#2240). The flag lives in `.cargo/config.toml`, so
//! this fails if a build stops picking it up.

use crate::support;
#[tokio::test]
async fn sqlite_is_built_without_memory_statistics() {
    let (_store, pool, _guard) = support::new_store_with_pool("slimm-sqlite-flags").await;
    let options: Vec<String> = sqlx::query_scalar("PRAGMA compile_options")
        .fetch_all(&pool)
        .await
        .unwrap();
    assert!(
        options.iter().any(|o| o == "DEFAULT_MEMSTATUS=0"),
        "compile options: {options:?}"
    );
}

/// Search is FTS5; the two that nothing uses stay out of the binary.
#[tokio::test]
async fn sqlite_is_built_without_the_modules_no_schema_uses() {
    let (_store, pool, _guard) = support::new_store_with_pool("slimm-sqlite-modules").await;
    let options: Vec<String> = sqlx::query_scalar("PRAGMA compile_options")
        .fetch_all(&pool)
        .await
        .unwrap();
    let has = |name: &str| options.iter().any(|o| o == name);
    assert!(has("ENABLE_FTS5") && has("ENABLE_RTREE"), "{options:?}");
    assert!(
        !has("ENABLE_FTS3") && !has("ENABLE_DBSTAT_VTAB"),
        "{options:?}"
    );
}

/// SQLite does not list this one. Without it each commit is flushed with fsync, three times as slow.
#[test]
fn sqlite_is_built_to_flush_with_fdatasync() {
    let flags = option_env!("LIBSQLITE3_FLAGS").unwrap_or_default();
    assert!(flags.contains("-DHAVE_FDATASYNC=1"), "flags: {flags:?}");
}
