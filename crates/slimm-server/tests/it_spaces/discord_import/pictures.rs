// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Profile pictures come with the messages, not after hours of files.

use std::time::Duration;

use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;
use slimm_server::hub::Event;

use super::world::Side;

const PEOPLE_WITHOUT: &str =
    "SELECT COUNT(*) FROM imported_people p JOIN users u ON u.id = p.user_id
    WHERE u.is_webhook = 1 AND p.avatar IS NOT NULL AND u.avatar_updated_at IS NULL";
const PEOPLE_WITH: &str = "SELECT COUNT(*) FROM users WHERE avatar_updated_at IS NOT NULL";
const POSTS_WITHOUT: &str =
    "SELECT COUNT(*) FROM webhook_message_pictures WHERE url LIKE 'https:%'";
const POSTS_WITH: &str =
    "SELECT COUNT(*) FROM webhook_message_pictures WHERE url NOT LIKE 'https:%'";

#[tokio::test(flavor = "multi_thread")]
async fn every_picture_is_here_while_files_still_come() {
    let spec = Spec {
        messages: 2500,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new("import-pictures-first", spec).await;
    let mut heard = side.state.hub.subscribe();
    side.begin_agreed().await;
    // Every file is refused for a minute, so none is here before this test is over.
    side.fake.faults().change(|plan| {
        plan.no_files = true;
        plan.no_files_for = 60;
    });
    side.start(Options::default()).await;
    side.until(|s| s.phase == "finishing").await;
    let mut missing = (i64::MAX, i64::MAX);
    for _ in 0..1000 {
        missing = (
            side.count(PEOPLE_WITHOUT).await,
            side.count(POSTS_WITHOUT).await,
        );
        if missing == (0, 0) {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let status = side.status().await;
    assert_eq!(status.state, "running", "{status:?}");
    assert!(status.progress.files_waiting > 0, "{status:?}");
    assert_eq!(missing, (0, 0), "people and posts without their picture");
    assert!(side.count(PEOPLE_WITH).await > 0 && side.count(POSTS_WITH).await > 0);
    let mut is_told = false;
    while let Ok(event) = heard.try_recv() {
        is_told |= matches!(event, Event::ImportedPeopleChanged);
    }
    assert!(is_told, "open apps go on showing people without a picture");
}
