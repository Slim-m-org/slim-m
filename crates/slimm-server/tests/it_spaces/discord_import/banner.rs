// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server's banner as the Space's: taken with name and picture, once, and never over a
//! person's own.

use std::time::Duration;

use slimm_fake_discord::{Fake, Spec};
use slimm_server::discord::import::{
    Difference, Imports, Options, copy_missing_banner, spawn_resume,
};

use super::removal::{name, removed};
use super::world::{Side, config, discord};

const HASH: &str = "a_0123456789abcdef0123456789abcdef";

fn small(seed: u64) -> Spec {
    Spec {
        seed,
        messages: 100,
        people: 10,
        ..Spec::default()
    }
}

fn brief() -> Options {
    Options {
        files: false,
        avatars: false,
        ..Options::default()
    }
}

fn unnamed() -> Options {
    Options {
        identity: false,
        ..brief()
    }
}

fn set_banner(fake: &Fake) {
    fake.faults()
        .change(|plan| plan.banner = Some(HASH.to_owned()));
}

async fn space(prefix: &str) -> Side {
    let side = Side::new(prefix, small(1)).await;
    set_banner(&side.fake);
    side
}

async fn banner(side: &Side) -> Option<Vec<u8>> {
    let landing = side.state.store.space_landing().await.unwrap();
    landing.banner_updated_at?;
    Some(side.state.media.read_space_banner().await.unwrap())
}

async fn own_banner(side: &Side) {
    let media = &side.state.media;
    media.write_space_banner(b"our own".to_vec()).await.unwrap();
    let store = &side.state.store;
    store.set_space_banner(Some(1)).await.unwrap();
}

async fn remove_banner(side: &Side) {
    side.state.store.set_space_banner(None).await.unwrap();
}

/// What a server from before banners left behind: the kept server and nothing about its banner.
async fn as_copied_earlier(side: &Side) {
    sqlx::query("DELETE FROM discord_objects WHERE kind = 'space_banner'")
        .execute(&side.pool)
        .await
        .unwrap();
    remove_banner(side).await;
}

fn pictures_lost(report: &[Difference]) -> usize {
    let lost = |d: &&Difference| d.kind == "picture" && d.detail.contains("banner");
    report.iter().filter(lost).count()
}

/// Copies another server into the same Space and leaves it connected to that one.
async fn copy_of_another(side: &mut Side, options: Options) {
    let (base, fake) = discord(small(77)).await;
    set_banner(&fake);
    side.fake = fake;
    side.state.discord_imports = Imports::with(config(&base));
    side.copy(options).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_copy_takes_the_banner() {
    let side = space("banner-new").await;
    let report = side.copy(brief()).await;
    let stored = banner(&side).await.expect("a banner");
    let stored = image::load_from_memory(&stored).unwrap();
    assert_eq!((stored.width(), stored.height()), (1280, 320));
    assert_eq!(pictures_lost(&report), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_without_name_and_picture_takes_no_banner_then_or_later() {
    let side = space("banner-unnamed").await;
    side.copy(unnamed()).await;
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(banner(&side).await, None);
    assert_eq!(side.fake.faults().banners_asked(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_earlier_copy_gets_it_once_without_the_bot() {
    let side = space("banner-earlier").await;
    side.copy(brief()).await;
    as_copied_earlier(&side).await;
    side.fake.faults().change(|plan| plan.token_revoked = true);
    assert!(!copy_missing_banner(&side.state).await);
    assert!(banner(&side).await.is_some());

    remove_banner(&side).await;
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(banner(&side).await, None);
    side.fake.faults().change(|plan| plan.token_revoked = false);
    side.copy(brief()).await;
    assert_eq!(banner(&side).await, None, "a later copy brought it back");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_banner_of_the_spaces_own_stays() {
    let side = space("banner-own").await;
    own_banner(&side).await;
    side.copy(brief()).await;
    assert_eq!(banner(&side).await.unwrap(), b"our own");

    as_copied_earlier(&side).await;
    own_banner(&side).await;
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(banner(&side).await.unwrap(), b"our own");
    remove_banner(&side).await;
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(banner(&side).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_broken_picture_is_noted_and_tried_again_a_few_times() {
    let side = space("banner-broken").await;
    side.fake.faults().change(|plan| plan.broken_banner = true);
    let report = side.copy(brief()).await;
    assert_eq!(pictures_lost(&report), 1, "{report:?}");
    assert_eq!(banner(&side).await, None);

    assert!(copy_missing_banner(&side.state).await);
    side.fake.faults().change(|plan| plan.broken_banner = false);
    assert!(!copy_missing_banner(&side.state).await);
    assert!(banner(&side).await.is_some());

    as_copied_earlier(&side).await;
    side.fake.faults().change(|plan| plan.broken_banner = true);
    for _ in 0..4 {
        assert!(copy_missing_banner(&side.state).await);
    }
    assert!(!copy_missing_banner(&side.state).await);
    let asked = side.fake.faults().banners_asked();
    side.fake.faults().change(|plan| plan.broken_banner = false);
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(side.fake.faults().banners_asked(), asked);
    assert_eq!(banner(&side).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_without_a_banner_leaves_the_space_without_one() {
    let side = Side::new("banner-none", small(1)).await;
    let report = side.copy(brief()).await;
    assert_eq!(banner(&side).await, None);
    assert_eq!(pictures_lost(&report), 0);
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(side.fake.faults().banners_asked(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_restart_in_the_middle_tries_again() {
    let mut side = space("banner-restart").await;
    side.copy(brief()).await;
    as_copied_earlier(&side).await;
    side.fake.faults().change(|plan| plan.hang_banner = true);
    let asked = side.fake.faults().banners_asked();
    let state = side.state.clone();
    let first = tokio::spawn(async move { copy_missing_banner(&state).await });
    while side.fake.faults().banners_asked() == asked {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    first.abort();
    side.fake.faults().change(|plan| plan.hang_banner = false);
    side.restarted().await;
    spawn_resume(side.state.clone());
    for _ in 0..500 {
        if banner(&side).await.is_some() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    panic!("the banner never came after the restart");
}

#[tokio::test(flavor = "multi_thread")]
async fn another_server_does_not_replace_it() {
    let mut side = space("banner-second").await;
    side.copy(brief()).await;
    let first = banner(&side).await.expect("a banner");
    copy_of_another(&mut side, brief()).await;
    assert_eq!(banner(&side).await.unwrap(), first);
    remove_banner(&side).await;
    copy_of_another(&mut side, brief()).await;
    assert_eq!(banner(&side).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_first_server_counts_even_when_it_had_none() {
    let mut side = Side::new("banner-first-none", small(1)).await;
    side.copy(brief()).await;
    copy_of_another(&mut side, brief()).await;
    assert_eq!(banner(&side).await, None);
    as_copied_earlier(&side).await;
    assert!(!copy_missing_banner(&side.state).await);
    assert_eq!(banner(&side).await, None);
}

async fn remove_server(side: &Side) {
    let imports = side.imports();
    let name = name(side).await;
    let begun = imports.remove(&side.state, side.admin, &name).await;
    begun.unwrap();
    removed(side).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removed_server_takes_its_banner_along_and_the_next_brings_its_own() {
    let mut side = space("banner-removed").await;
    side.with_keeper().await;
    side.copy(brief()).await;
    let first = banner(&side).await.expect("a banner");
    remove_server(&side).await;
    assert_eq!(banner(&side).await, None);
    assert!(side.state.media.read_space_banner().await.is_err());
    copy_of_another(&mut side, brief()).await;
    let second = banner(&side).await.expect("that of the other server");
    assert_ne!(first, second);

    // One that somebody here chose since then is not the server's.
    own_banner(&side).await;
    remove_server(&side).await;
    assert_eq!(banner(&side).await.unwrap(), b"our own");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_banner_that_comes_after_its_server_went_is_not_taken() {
    let mut side = space("banner-late").await;
    side.with_keeper().await;
    side.copy(brief()).await;
    as_copied_earlier(&side).await;
    side.fake.faults().change(|plan| plan.hold_banner = true);
    let asked = side.fake.faults().banners_asked();
    let state = side.state.clone();
    let look = tokio::spawn(async move { copy_missing_banner(&state).await });
    while side.fake.faults().banners_asked() == asked {
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    remove_server(&side).await;
    side.fake.faults().change(|plan| plan.hold_banner = false);
    look.await.unwrap();
    assert_eq!(banner(&side).await, None);
    copy_of_another(&mut side, brief()).await;
    assert!(banner(&side).await.is_some(), "the next server's own");
}
