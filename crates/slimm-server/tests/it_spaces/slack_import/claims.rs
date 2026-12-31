// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Somebody from Slack who comes here, with a code of an administrator.

use axum::http::StatusCode;
use serde_json::json;
use slimm_server::store::LinkedAccount;

use super::world::Desk;
use crate::support::overwrite_harness::KNOWN_PASSWORD;

#[tokio::test(flavor = "multi_thread")]
async fn a_code_makes_a_member_who_they_were() {
    let desk = Desk::new("slack-claim").await;
    desk.copy(&desk.small(false)).await;
    let store = &desk.state.store;
    let hash = desk.state.auth.hash_password(KNOWN_PASSWORD.to_owned());
    sqlx::query("UPDATE users SET password_hash = ? WHERE id = ?")
        .bind(hash.await.unwrap())
        .bind(desk.owner)
        .execute(&desk.pool)
        .await
        .unwrap();
    let ben: slimm_server::ids::UserId =
        sqlx::query_scalar("SELECT id FROM users WHERE username = 'ben@slack'")
            .fetch_one(&desk.pool)
            .await
            .unwrap();
    let member = store.create_user("benjamin", "Benjamin").await.unwrap().id;
    // Who somebody is on Discord says nothing about who they are on Slack.
    let account = LinkedAccount {
        provider: "discord".to_owned(),
        external_id: "175928847299117063".to_owned(),
        username: "ben".to_owned(),
        display_name: None,
        workspace: None,
        linked_at: 1,
        avatar_updated_at: None,
        share_activity: false,
    };
    store.save_linked_account(member, &account).await.unwrap();
    let (media, name) = (&desk.state.media, member.to_string());
    let linked = media.write_linked_avatar("discord", &name, b"of Discord".to_vec());
    linked.await.unwrap();
    let path = format!("/discord-import/people/{ben}/claim-code");
    let (status, issued) = desk
        .ask(("POST", &path), json!({ "password": KNOWN_PASSWORD }))
        .await;
    assert_eq!(status, StatusCode::OK, "{issued}");
    let token = store
        .open_session(member, "cli")
        .await
        .unwrap()
        .access_token;
    let code = json!({ "code": issued["code"] });
    let (status, claimed) = desk
        .ask_as(&token, ("POST", "/me/discord-claim"), code)
        .await;
    assert!(status.is_success(), "{status} {claimed}");
    let began = std::time::Instant::now();
    while desk.said("old-crew").await[0].0 != "Benjamin" {
        assert!(
            began.elapsed().as_secs() < 30,
            "{:?}",
            desk.said("old-crew").await
        );
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    let profile = store.user_profile(member).await.unwrap().unwrap();
    assert_eq!(profile.avatar_updated_at, None);
    // The next export finds them.
    desk.copy(&desk.small(false)).await;
    assert_eq!(desk.said("old-crew").await[0].0, "Benjamin");
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM messages WHERE author_id = ?")
        .bind(ben)
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    assert_eq!(left, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn hidden_people_are_members_of_slack() {
    let desk = Desk::new("slack-hidden").await;
    desk.copy(&desk.small(false)).await;
    let shown = desk.said("old-crew").await;
    let names = ("PUT", "/discord-import/names");
    for (is_shown, name) in [(false, "Slack member"), (true, shown[0].0.as_str())] {
        let (status, _) = desk.ask(names, json!({ "shown": is_shown })).await;
        assert!(status.is_success());
        assert_eq!(desk.said("old-crew").await[0].0, name);
    }
}
