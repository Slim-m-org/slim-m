// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A `nickname_set` audit line keeps the new name as its reason, so deleting the
//! subject has to clear it, and only it.

use crate::support;

use slimm_server::store::Store;

type Line = (String, Vec<u8>, Option<String>);

async fn lines(pool: &sqlx::SqlitePool) -> Vec<Line> {
    sqlx::query_as("SELECT action, subject_id, reason FROM moderation_audit_log ORDER BY id")
        .fetch_all(pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn deleting_an_account_clears_only_the_nicknames_it_was_given() {
    let (path, _guard) = support::TestDbGuard::new("slimm-anon-nickname");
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
    let bob = store
        .create_account("bob", "Bob", "not-a-real-hash")
        .await
        .unwrap();
    let carol = store
        .create_account("carol", "Carol", "not-a-real-hash")
        .await
        .unwrap();

    store.set_nickname(bob.id, "Bobby", admin.id).await.unwrap();
    store.set_nickname(carol.id, "Caz", admin.id).await.unwrap();
    store.set_nickname(carol.id, "Cazza", bob.id).await.unwrap();
    store
        .set_nickname(bob.id, "Robert", admin.id)
        .await
        .unwrap();
    store
        .set_member_timeout(bob.id, i64::MAX, Some("spam"), admin.id)
        .await
        .unwrap();
    store
        .record_voice_kick(admin.id, bob.id, Some("General"))
        .await
        .unwrap();

    let line = |action: &str, subject: slimm_server::ids::UserId, reason: Option<&str>| {
        (
            action.to_owned(),
            subject.0.as_bytes().to_vec(),
            reason.map(str::to_owned),
        )
    };
    let others = [
        line("nickname_set", carol.id, Some("Caz")),
        line("nickname_set", carol.id, Some("Cazza")),
    ];
    let kept = [
        line("timeout", bob.id, Some("spam")),
        line("voice_kick", bob.id, Some("General")),
    ];
    let expected = |first: Option<&str>, second: Option<&str>| {
        let mut all = vec![line("nickname_set", bob.id, first)];
        all.extend(others.clone());
        all.push(line("nickname_set", bob.id, second));
        all.extend(kept.clone());
        all
    };
    assert_eq!(lines(&pool).await, expected(Some("Bobby"), Some("Robert")));

    store.delete_account(bob.id).await.unwrap();

    assert_eq!(lines(&pool).await, expected(None, None));
}
