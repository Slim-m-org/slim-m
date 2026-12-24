// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Finding copied people by name, for a search of what they wrote.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::permissions::Permissions;

use super::api::{ask, token_with};
use super::claims::links;
use super::world::Side;

#[tokio::test(flavor = "multi_thread")]
async fn copied_people_are_found_by_name_unless_their_names_are_hidden() {
    let side = Side::new("import-found", Spec::default()).await;
    side.copy(Options::default()).await;
    let people = [(6, "Zoë Ärmel"), (8, "ärmelkanal"), (5, "Kurt")];
    for (n, name) in people {
        let id = side.id(Kind::User, side.fake.world().people.id(n)).await;
        sqlx::query("UPDATE users SET display_name = ? WHERE id = ?")
            .bind(name)
            .bind(id)
            .execute(&side.pool)
            .await
            .unwrap();
    }
    let robot = "UPDATE users SET display_name = 'zz-robot' WHERE id =
        (SELECT user_id FROM imported_people WHERE is_bot = 1 AND is_webhook = 0
           AND EXISTS (SELECT 1 FROM messages m WHERE m.author_id = user_id) LIMIT 1)";
    let named = sqlx::query(robot).execute(&side.pool).await.unwrap();
    assert_eq!(named.rows_affected(), 1);
    // Somebody known from the ban list alone: a name with nothing to find behind it.
    let silent = side.id(Kind::User, side.fake.world().people.id(7)).await;
    for sql in [
        "UPDATE users SET display_name = 'zz-silent' WHERE id = ?",
        "UPDATE messages SET deleted_at = 1 WHERE author_id = ?",
    ] {
        let done = sqlx::query(sql).bind(silent).execute(&side.pool).await;
        assert!(done.unwrap().rows_affected() > 0);
    }
    // No claim code can be made for them, but their words can be looked for.
    let ban = "UPDATE imported_people SET is_banned = 1 WHERE user_id = ?";
    let banned = side.id(Kind::User, side.fake.world().people.id(8)).await;
    let done = sqlx::query(ban).bind(banned).execute(&side.pool).await;
    assert_eq!(done.unwrap().rows_affected(), 1);
    let reader = token_with(&side, Permissions::SEND_MESSAGES).await;
    let find = async |query: &str| {
        let path = format!("/imported-people?{query}");
        ask(&side, &reader, ("GET", &path), Value::Null).await
    };
    let names = async |query: &str| -> Vec<String> {
        let (status, found) = find(query).await;
        assert_eq!(status, StatusCode::OK, "{found}");
        let found = found.as_array().unwrap();
        assert!(found.iter().all(|user| user["is_imported"] == json!(true)));
        let names = found.iter().map(|user| user["display_name"].as_str());
        names.map(|name| name.unwrap().to_owned()).collect()
    };
    // Those that begin with it first, whatever the case.
    let armel = "q=%C3%84RMEL";
    assert_eq!(names(armel).await, ["ärmelkanal", "Zoë Ärmel"]);
    assert_eq!(names("q=%C3%A4rmel&limit=1").await, ["ärmelkanal"]);
    assert_eq!(names("q=%C3%A4rmel&people_only=true").await, ["Zoë Ärmel"]);
    assert_eq!(names("").await.len(), 20);
    assert!(names("q=zz-sil").await.is_empty());
    let long = format!("q={}", "a".repeat(101));
    for bad in ["limit=0", "limit=51", &long] {
        assert_eq!(find(bad).await.0, StatusCode::BAD_REQUEST, "{bad}");
    }
    assert_eq!(names("q=zz-rob").await, ["zz-robot"]);
    assert!(names("q=zz-rob&people_only=true").await.is_empty());

    // Whoever has an account here is in the member list.
    let store = &side.state.store;
    let kurt = store.create_user("kurt", "Kurt K").await.unwrap().id;
    links(&side, kurt, side.fake.world().people.id(5) as i64).await;
    assert!(!names("q=kurt").await.contains(&"Kurt".to_owned()));
    side.imports().show_names(&side.state, false).await.unwrap();
    for query in [armel, "", "q=kanal"] {
        assert!(names(query).await.is_empty(), "{query}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_can_view_no_channel_finds_nobody() {
    let side = Side::new("import-found-unread", Spec::default()).await;
    side.copy(Options::default()).await;
    let member = token_with(&side, Permissions::SEND_MESSAGES).await;
    let find = async || {
        let (status, found) = ask(&side, &member, ("GET", "/imported-people"), Value::Null).await;
        assert_eq!(status, StatusCode::OK, "{found}");
        found.as_array().unwrap().len()
    };
    assert!(find().await > 0);
    for sql in [
        "DELETE FROM channel_overwrites",
        "UPDATE roles SET permissions = 0 WHERE is_everyone = 1",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    assert_eq!(find().await, 0);
}
