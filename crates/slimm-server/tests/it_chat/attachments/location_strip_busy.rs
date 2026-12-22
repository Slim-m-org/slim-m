// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A photo whose position cannot be removed for want of memory right now is refused to be tried
//! again, never stored with the position the space was told to drop.

use std::time::Duration;

use axum::http::StatusCode;
use slimm_server::media::{Media, MemoryBudget};
use tower::ServiceExt;

use super::compression::{GPS_RATIONALS, MIB, contains, fetch, phone_photo, space_with, upload_as};
use crate::attachments::fixtures::request_bytes;

#[tokio::test]
async fn a_photo_with_no_memory_to_strip_it_is_asked_to_retry_not_stored_with_its_position() {
    let budget = MemoryBudget::new(8 * MIB, Duration::from_millis(50));
    let space = space_with(Media::for_tests().with_memory_budget(budget.clone())).await;
    let busy = budget.admit_within(8 * MIB, Duration::from_secs(1)).await;
    let photo = phone_photo();

    let refused = space
        .app
        .clone()
        .oneshot(request_bytes(
            "POST",
            "/attachments?filename=IMG_0001.jpg",
            &space.member,
            photo.clone(),
        ))
        .await
        .unwrap();
    assert_eq!(refused.status(), StatusCode::SERVICE_UNAVAILABLE);

    drop(busy);
    let stored = upload_as(&space, "IMG_0001.jpg", photo).await;
    let (_, _, body) = fetch(&space, stored["id"].as_str().unwrap(), "").await;
    assert!(!contains(&body, &GPS_RATIONALS));
}
