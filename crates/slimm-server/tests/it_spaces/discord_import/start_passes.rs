// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a start puts right in a Space that an older server copied: one thing after another, over
//! a restart, and once.

use std::collections::HashSet;
use std::time::Duration;

use slimm_server::discord::import::{Options, spawn_resume};

use super::claimed_pictures::with_a_picture;
use super::claims::{links, until};
use super::elsewhere::{Copied, GONE, is_right, words};

const DONE: &str = "SELECT COUNT(*) FROM server_meta
    WHERE key IN ('copied_people_mended', 'copied_roles_exact', 'claimed_pictures_given')";
/// What an older server left: small pictures of people, no banner, and no word of either.
const AS_AN_OLDER_ONE: [&str; 3] = [
    "UPDATE imported_people SET avatar_stored = avatar WHERE avatar IS NOT NULL",
    "DELETE FROM discord_objects WHERE kind = 'space_banner'",
    "DELETE FROM server_meta
      WHERE key IN ('copied_people_mended', 'copied_roles_exact', 'claimed_pictures_given')",
];

async fn has_banner(it: &Copied) -> bool {
    let landing = it.side.state.store.space_landing().await.unwrap();
    landing.banner_updated_at.is_some()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_old_copy_is_put_right_one_thing_after_another_and_once() {
    let (mut it, ids) = Copied::before("start-passes", &words()).await;
    let fake = it.side.fake.clone();
    let faults = fake.faults();
    faults.change(|plan| {
        plan.banner = Some("0123456789abcdef0123456789abcdef".to_owned());
        plan.gone_pictures = HashSet::from([GONE]);
    });
    it.side.copy(Options::default()).await;
    let store = it.side.state.store.clone();
    let (discord, _) = with_a_picture(&it.side).await;
    let member = store.create_user("robin", "Robin").await.unwrap().id;
    links(&it.side, member, discord).await;

    store.clear_avatar(member).await.unwrap();
    store.set_space_banner(None).await.unwrap();
    for sql in AS_AN_OLDER_ONE {
        sqlx::query(sql).execute(&it.side.pool).await.unwrap();
    }
    it.as_before(&[
        (ids[0], "one :Party_0: two :wow:"),
        (ids[1], "lost :old_one:"),
    ])
    .await;
    faults.change(|plan| {
        plan.token_revoked = true;
        plan.hang_banner = true;
    });

    let (banners, pictures) = (faults.banners_asked(), faults.pictures_asked().len());
    it.side.restarted().await;
    spawn_resume(it.side.state.clone());
    until(async || faults.banners_asked() > banners).await;
    tokio::time::sleep(Duration::from_millis(500)).await;
    let asked = faults.pictures_asked();
    assert_eq!(asked.len(), pictures, "beside the banner: {asked:?}");

    // The process dies in the middle of it.
    faults.change(|plan| plan.hang_banner = false);
    it.side.restarted().await;
    spawn_resume(it.side.state.clone());
    let emoji = "SELECT COUNT(*) FROM copied_emoji";
    until(async || it.side.count(DONE).await == 3 && it.side.count(emoji).await > 0).await;
    it.mend().await;
    assert!(has_banner(&it).await);
    is_right(&it, &ids).await;
    let member = store.user_profile(member).await.unwrap().unwrap();
    assert!(member.avatar_updated_at.is_some());
    let asked = faults.pictures_asked().split_off(pictures);
    let is_emoji = |path: &String| path.starts_with("emojis/");
    let people = asked.iter().take_while(|path| !is_emoji(path)).count();
    assert!(people > 5, "{asked:?}");
    assert!(asked[people..].iter().all(is_emoji), "{asked:?}");
    let once: HashSet<&String> = asked.iter().collect();
    assert_eq!(once.len(), asked.len(), "asked twice: {asked:?}");

    let before = (faults.banners_asked(), faults.pictures_asked().len());
    it.side.restarted().await;
    spawn_resume(it.side.state.clone());
    tokio::time::sleep(Duration::from_secs(1)).await;
    let after = (faults.banners_asked(), faults.pictures_asked().len());
    assert_eq!(after, before, "nothing is left to do");
}
