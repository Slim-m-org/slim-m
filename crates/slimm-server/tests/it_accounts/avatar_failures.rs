// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A failed avatar write or read answers 500, and a failed write never marks
//! the avatar as set (issue 2100).

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use slimm_server::media::Media;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::support;
fn app(store: Store, media: Media) -> Router {
    support::app::builder(store).media(media).router()
}

fn request(method: &str, uri: &str, token: &str, body: Vec<u8>) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .body(Body::from(body))
        .unwrap()
}

async fn world(
    name: &str,
) -> (
    Store,
    String,
    String,
    std::path::PathBuf,
    Vec<support::TestDirGuard>,
    support::TestDbGuard,
) {
    let (store, db_guard) = support::overwrite_harness::new_store(name).await;
    let (token, user_id) = support::overwrite_harness::register(&store, "alice").await;
    let (root, dir_guard) = support::TestDirGuard::new(name);
    (store, token, user_id, root, vec![dir_guard], db_guard)
}

#[tokio::test]
async fn a_failed_write_answers_500_and_leaves_no_avatar_set() {
    let (store, token, user_id, root, _dirs, _db) = world("slimm-avatar-write-fail").await;
    let media = Media::new(&root, 1 << 20).unwrap();
    std::fs::remove_dir_all(root.join("avatars")).unwrap();
    std::fs::write(root.join("avatars"), b"not a directory").unwrap();
    let app = app(store.clone(), media);

    let response = app
        .oneshot(request(
            "POST",
            "/me/avatar",
            &token,
            support::images::small_png(),
        ))
        .await
        .unwrap();

    assert_eq!(response.status(), StatusCode::INTERNAL_SERVER_ERROR);
    let user = store
        .user_profile(slimm_server::ids::UserId(user_id.parse().unwrap()))
        .await
        .unwrap()
        .unwrap();
    assert!(
        user.avatar_updated_at.is_none(),
        "an avatar with no file was marked set"
    );
}

#[tokio::test]
async fn a_picture_without_a_file_is_none_and_one_that_cannot_be_read_is_a_failure() {
    let (store, token, user_id, root, _dirs, _db) = world("slimm-avatar-read-fail").await;
    let media = Media::new(&root, 1 << 20).unwrap();
    let app = app(store, media);
    for (look, file) in [
        ("avatar", user_id.clone()),
        ("banner", format!("banner-{user_id}")),
        ("call-tile-picture", format!("call-tile-{user_id}")),
    ] {
        let picture = support::images::small_png();
        let sent = request("POST", &format!("/me/{look}"), &token, picture);
        let uploaded = app.clone().oneshot(sent).await.unwrap();
        assert_eq!(uploaded.status(), StatusCode::OK, "{look}");
        let fetch = async || {
            let path = format!("/users/{user_id}/{look}");
            let asked = request("GET", &path, &token, Vec::new());
            app.clone().oneshot(asked).await.unwrap().status()
        };
        assert_eq!(fetch().await, StatusCode::OK, "{look}");
        let file = root.join("avatars").join(file);
        std::fs::remove_file(&file).unwrap();
        assert_eq!(fetch().await, StatusCode::NOT_FOUND, "{look}");
        std::fs::create_dir(&file).unwrap();
        assert_eq!(fetch().await, StatusCode::INTERNAL_SERVER_ERROR, "{look}");
    }
}
