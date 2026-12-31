// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The picture of a copied account goes to whoever claims it and has none.

use std::time::Duration;

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Options, spawn_resume};
use slimm_server::hub::Event;
use slimm_server::ids::UserId;

use super::claims::{links, until};
use super::world::Side;

const MARKED: &str = "SELECT COUNT(*) FROM server_meta WHERE key = 'claimed_pictures_given'";

/// Somebody who has one on Discord, whether or not it was copied.
pub(super) async fn with_a_picture(side: &Side) -> (i64, UserId) {
    sqlx::query_as(
        "SELECT snowflake, user_id FROM imported_people
          WHERE avatar IS NOT NULL AND is_bot = 0 AND is_webhook = 0 AND is_banned = 0
          ORDER BY snowflake LIMIT 1",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap()
}

async fn space(prefix: &str, options: Options) -> (Side, i64, UserId, UserId) {
    let spec = Spec {
        messages: 200,
        people: 10,
        ..Spec::default()
    };
    let side = Side::new(prefix, spec).await;
    side.with_keeper().await;
    side.copy(options).await;
    let (discord, imported) = with_a_picture(&side).await;
    let member = side.state.store.create_user("robin", "Robin").await;
    (side, discord, imported, member.unwrap().id)
}

async fn picture(side: &Side, user: UserId) -> Option<Vec<u8>> {
    let profile = side.state.store.user_profile(user).await.unwrap().unwrap();
    profile.avatar_updated_at?;
    let read = side.state.media.read_avatar(&user.to_string()).await;
    Some(read.unwrap())
}

async fn sets(side: &Side, member: UserId, bytes: &[u8]) {
    let (media, name) = (&side.state.media, member.to_string());
    media.write_avatar(&name, bytes.to_vec()).await.unwrap();
    side.state.store.set_avatar_updated(member).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_without_one_gets_the_picture_of_the_account_they_claim() {
    let (side, discord, imported, member) = space("claim-picture", Options::default()).await;
    let theirs = picture(&side, imported).await.expect("a copied picture");
    let mut heard = side.state.hub.subscribe();
    links(&side, member, discord).await;
    assert_eq!(picture(&side, member).await, Some(theirs));
    let mut is_told = false;
    while let Ok(news) = heard.try_recv() {
        let event = match news {
            Event::Stamped { event, .. } => *event,
            event => event,
        };
        is_told |= matches!(event, Event::ProfileChanged(user) if user == member);
    }
    assert!(is_told, "open apps would go on without it");

    // Who removes it wants none, whatever is linked or started later.
    side.state.store.clear_avatar(member).await.unwrap();
    links(&side, member, discord).await;
    assert_eq!(picture(&side, member).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_picture_of_their_own_stays() {
    let (side, discord, _, member) = space("claim-picture-own", Options::default()).await;
    sets(&side, member, b"their own").await;
    links(&side, member, discord).await;
    assert_eq!(picture(&side, member).await.unwrap(), b"their own");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_without_pictures_leaves_the_one_that_came_with_the_link() {
    let options = Options {
        avatars: false,
        ..Options::default()
    };
    let (side, discord, _, member) = space("claim-picture-link", options).await;
    let (media, name) = (&side.state.media, member.to_string());
    let linked = media.write_linked_avatar("discord", &name, b"linked".to_vec());
    linked.await.unwrap();
    links(&side, member, discord).await;
    assert_eq!(picture(&side, member).await.unwrap(), b"linked");
}

#[tokio::test(flavor = "multi_thread")]
async fn who_claimed_before_the_update_gets_it_once() {
    let (mut side, discord, imported, member) =
        space("claim-picture-earlier", Options::default()).await;
    let theirs = picture(&side, imported).await;
    assert!(theirs.is_some());
    links(&side, member, discord).await;
    side.state.store.clear_avatar(member).await.unwrap();
    assert_eq!(side.count(MARKED).await, 0);
    side.restarted().await;
    spawn_resume(side.state.clone());
    until(async || side.count(MARKED).await == 1).await;
    assert_eq!(picture(&side, member).await, theirs);

    side.state.store.clear_avatar(member).await.unwrap();
    side.restarted().await;
    spawn_resume(side.state.clone());
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(picture(&side, member).await, None, "it was removed");
}
