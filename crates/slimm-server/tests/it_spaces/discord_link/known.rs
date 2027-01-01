// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Discord says about somebody holds for them here too, also when they linked their account.

use serde_json::{Value, json};
use slimm_fake_discord::Overwrite;
use slimm_server::discord::link::Options;

use super::world::{Linked, Member, small, until};

const SEND: u64 = 1 << 11;

/// A link in which person 6 there is `ann` here.
async fn linked(prefix: &str) -> (Linked, Member) {
    let link = Linked::copied(prefix, small()).await;
    let number = link.fake().world().people.id(6);
    let ann = link.member("ann", Some(number)).await;
    link.begin().await;
    (link, ann)
}

async fn follow_bans(link: &Linked) {
    let options = Options {
        follow_bans: true,
        ..Options::default()
    };
    let links = link.links();
    links
        .choose(&link.side.state, (&options, None))
        .await
        .unwrap();
}

/// Says it here, and tells whether it went there before what somebody else said after it.
async fn is_carried(link: &Linked, ann: &Member, text: &str) -> bool {
    let general = link.channel("general");
    link.say(ann, general, text).await;
    link.settled().await;
    link.words_there(general).iter().any(|words| words == text)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_ban_there_silences_a_linked_account_at_once() {
    let (mut link, ann) = linked("link-known-ban").await;
    let general = link.channel("general");
    assert!(is_carried(&link, &ann, "before").await);
    link.fake().ban(6);
    link.heard(general).await;
    assert!(!is_carried(&link, &ann, "banned").await);
    link.fake().unban(6);
    link.fake().join(6);
    link.heard(general).await;
    assert!(is_carried(&link, &ann, "back again").await);

    // Nobody listened this time, so only the list of bans tells.
    link.links().halt().await;
    link.fake().ban_quietly(6);
    link.fake().log().cut(true);
    link.restart().await;
    link.until_live().await;
    assert!(!is_carried(&link, &ann, "banned once more").await);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_role_taken_there_takes_the_right_to_write() {
    let (link, ann) = linked("link-known-role").await;
    let general = link.channel("general");
    let (role, number) = (
        link.fake().world().roles[0],
        link.fake().world().people.id(6),
    );
    let rule = |target, (allow, deny)| Overwrite {
        target,
        is_person: false,
        allow,
        deny,
    };
    let guild = link.fake().world().guild;
    let rules = [rule(guild, (0, SEND)), rule(role, (SEND, 0))];
    link.fake().set_rules(general, &rules);
    link.fake().announce_channel(general);
    link.fake().set_member_roles(number, &[role]);
    link.fake().announce_member(6);
    link.heard(general).await;
    assert!(is_carried(&link, &ann, "with the role").await);
    link.fake().set_member_roles(number, &[]);
    link.fake().announce_member(6);
    link.heard(general).await;
    assert!(!is_carried(&link, &ann, "without it").await);
}

fn name_of(link: &Linked, text: &str) -> Value {
    let mut all = link.new_there(link.channel("general")).into_iter();
    let found = all.find(|message| message["content"] == text);
    found.expect("it was carried")["author"]["username"].clone()
}

/// A name chosen here could be that of a moderator there.
#[tokio::test(flavor = "multi_thread")]
async fn somebody_goes_without_a_sign_only_under_their_name_there() {
    let (link, ann) = linked("link-known-name").await;
    let general = link.channel("general");
    link.fake().set_nick(6, Some("Captain"));
    link.fake().announce_member(6);
    link.heard(general).await;
    assert!(is_carried(&link, &ann, "with a nickname").await);
    assert_eq!(name_of(&link, "with a nickname"), "Captain");

    sqlx::query("UPDATE users SET display_name = 'The Owner' WHERE id = ?")
        .bind(ann.id)
        .execute(&link.side.pool)
        .await
        .unwrap();
    assert!(is_carried(&link, &ann, "with a new name here").await);
    assert_eq!(name_of(&link, "with a new name here"), "Captain");

    link.fake().leave(6);
    link.heard(general).await;
    assert!(is_carried(&link, &ann, "after leaving").await);
    assert_eq!(name_of(&link, "after leaving"), "The Owner (slim-m)");
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_was_let_back_in_here_stays_until_a_new_ban() {
    let link = Linked::copied("link-known-return", small()).await;
    let number = link.fake().world().people.id(8);
    let ben = link.member("ben", Some(number)).await;
    link.begin().await;
    follow_bans(&link).await;
    let general = link.channel("general");
    let is_out = async || link.side.state.store.is_removed(ben.id).await.unwrap();
    link.fake().ban(8);
    until("the ban here", async || is_out().await.then_some(())).await;
    sqlx::query("DELETE FROM space_removals WHERE user_id = ?")
        .bind(ben.id)
        .execute(&link.side.pool)
        .await
        .unwrap();
    // Discord says it again, and it stands in the list that is read after a gap.
    let user = link.fake().world().people.user(8);
    link.fake().tell("GUILD_BAN_ADD", json!({ "user": user }));
    link.heard(general).await;
    link.compared_again().await;
    assert!(!is_out().await, "an old ban threw them out again");

    link.fake().unban(8);
    link.fake().ban(8);
    until("the new ban here", async || is_out().await.then_some(())).await;
}

/// The link does not judge what was before it.
#[tokio::test(flavor = "multi_thread")]
async fn bans_from_before_the_link_throw_nobody_out() {
    let link = Linked::copied("link-known-old-ban", small()).await;
    let people = [6, 8].map(|who| link.fake().world().people.id(who));
    let ann = link.member("ann", Some(people[0])).await;
    let ben = link.member("ben", Some(people[1])).await;
    link.fake().ban_quietly(6);
    link.agree().await;
    follow_bans(&link).await;
    link.links().start(&link.side.state).await.unwrap();
    link.until_live().await;
    assert!(!is_carried(&link, &ann, "banned there").await);
    assert!(!link.side.state.store.is_removed(ann.id).await.unwrap());
    // One that came while nobody listened is new.
    link.fake().ban_quietly(8);
    link.compared_again().await;
    assert!(link.side.state.store.is_removed(ben.id).await.unwrap());
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_runs_the_space_hears_that_bans_cannot_be_read() {
    let link = Linked::copied("link-known-no-list", small()).await;
    link.fake().faults().change(|plan| plan.no_bans = true);
    link.begin().await;
    assert!(link.is_alerted("bans").await);
    link.fake().faults().change(|plan| plan.no_bans = false);
    link.compared_again().await;
    assert!(!link.is_alerted("bans").await);
}
