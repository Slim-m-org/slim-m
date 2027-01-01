// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pictures posts through webhooks had on Discord are kept here, each once.

use std::time::{Duration, SystemTime};

use axum::http::StatusCode;
use serde_json::Value;
use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::http::link_preview::LinkPreviews;
use slimm_server::hub::Event;
use slimm_server::profile_sweep::collect_profile_files;
use uuid::Uuid;

use super::api::ask;
use super::world::Side;

const KEPT: &str = "SELECT COUNT(*) FROM discord_post_pictures";
const ELSEWHERE: &str = "SELECT COUNT(*) FROM webhook_message_pictures WHERE url LIKE 'https:%'";

async fn copied(prefix: &str) -> Side {
    let spec = Spec {
        messages: 3000,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    let store = &side.state.store;
    store.create_channel("lobby", "text").await.unwrap();
    side.copy(Options::default()).await;
    side
}

async fn files(side: &Side) -> usize {
    let all = side.state.media.profile_files().await.unwrap();
    all.iter()
        .filter(|(name, _)| name.starts_with("post-"))
        .count()
}

/// The oldest message with a picture of its own: its channel, and its id.
async fn shown_with_one(side: &Side) -> (Uuid, Uuid) {
    sqlx::query_as(
        "SELECT m.channel_id, m.id FROM webhook_message_pictures w JOIN messages m ON m.id = w.message_id
          ORDER BY m.id LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn each_picture_is_kept_once_and_shown_without_discord() {
    let mut side = copied("import-post-pictures").await;
    // With previews off nothing outside is ever asked for a picture.
    side.state.link_previews = LinkPreviews::for_test();
    side.state.link_previews.set_override(Some(false));
    let kept = side.count(KEPT).await;
    let posts = side
        .count("SELECT COUNT(*) FROM webhook_message_pictures")
        .await;
    assert!(kept > 1 && posts > kept, "{kept} {posts}");
    assert_eq!(files(&side).await as i64, kept);
    assert_eq!(side.count(ELSEWHERE).await, 0);

    let store = &side.state.store;
    let token = store
        .open_session(side.admin, "cli")
        .await
        .unwrap()
        .access_token;
    let (channel, id) = shown_with_one(&side).await;
    let path = format!("/channels/{channel}/messages/{id}");
    let (status, shown) = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    let picture = shown["webhook_avatar_token"].as_str().expect("a picture");
    let path = format!("/link-preview/image/{picture}");
    let (status, _) = ask(&side, &token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK);

    // Written again as an edit does; a copy without pictures still knows this one.
    let address = "UPDATE webhook_message_pictures SET url =
        (SELECT address FROM discord_post_pictures WHERE name = url) WHERE message_id = ?";
    let done = sqlx::query(address).bind(id).execute(&side.pool).await;
    assert_eq!(done.unwrap().rows_affected(), 1);
    assert_eq!(side.count(ELSEWHERE).await, 1);
    let options = Options {
        avatars: false,
        ..Options::default()
    };
    side.copy(options).await;
    assert_eq!(side.count(ELSEWHERE).await, 0);
    assert_eq!(
        (side.count(KEPT).await, files(&side).await as i64),
        (kept, kept)
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn open_apps_are_told_of_pictures_that_only_posts_have() {
    let mut side = copied("import-post-pictures-told").await;
    // News of the first copy would put off that of the next one.
    side.restarted().await;
    // As if one had not come yet, while everybody else is here with a face.
    let (_, id) = shown_with_one(&side).await;
    for sql in [
        "UPDATE webhook_message_pictures SET url =
            (SELECT address FROM discord_post_pictures WHERE name = url) WHERE message_id = ?1",
        "DELETE FROM discord_post_pictures WHERE address =
            (SELECT url FROM webhook_message_pictures WHERE message_id = ?1)",
    ] {
        let done = sqlx::query(sql).bind(id).execute(&side.pool).await;
        assert_eq!(done.unwrap().rows_affected(), 1, "{sql}");
    }
    let kept = side.count(KEPT).await;
    let mut heard = side.state.hub.subscribe();
    side.copy(Options::default()).await;
    assert_eq!(side.count(KEPT).await, kept + 1);
    let mut is_told = false;
    while let Ok(event) = heard.try_recv() {
        is_told |= matches!(event, Event::ImportedPeopleChanged);
    }
    assert!(is_told, "open channels go on showing posts without it");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_picture_goes_with_its_last_post() {
    let side = copied("import-post-pictures-gone").await;
    let kept = side.count(KEPT).await;
    let (_, id) = shown_with_one(&side).await;
    let same = "UPDATE messages SET deleted_at = 1 WHERE id IN (SELECT message_id FROM webhook_message_pictures
        WHERE url = (SELECT url FROM webhook_message_pictures WHERE message_id = ?))";
    sqlx::query(same)
        .bind(id)
        .execute(&side.pool)
        .await
        .unwrap();
    let (store, media) = (&side.state.store, &side.state.media);
    // Much later, when every file is old enough to be taken for a leak.
    let later = SystemTime::now() + Duration::from_secs(3 * 24 * 60 * 60);
    collect_profile_files(store, media, later).await.unwrap();
    assert_eq!(
        (side.count(KEPT).await, files(&side).await as i64),
        (kept - 1, kept - 1)
    );

    let name = side.status().await.guild.unwrap().1;
    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    super::removal::removed(&side).await;
    assert_eq!((side.count(KEPT).await, files(&side).await), (0, 0));
}
