// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which old messages a linked Slack account brings: those the export says are of the same person
//! in the same workspace, and nobody's when it does not say.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_slack::small;
use slimm_server::discord::import;
use slimm_server::ids::UserId;

use super::world::Desk;
use crate::support::slack_link::{link, with_slack};

const BEN: (&str, &str) = ("T0HARBOUR", "U0BEN");
const ELSEWHERE: (&str, &str) = ("T0OTHER", "U0BEN");

struct Member {
    id: UserId,
    token: String,
}

async fn member(desk: &Desk, name: &str) -> Member {
    let store = &desk.state.store;
    let id = store.create_user(name, name).await.unwrap().id;
    let token = store.open_session(id, "cli").await.unwrap().access_token;
    Member { id, token }
}

async fn links(desk: &Desk, member: &Member, who: (&str, &str)) {
    let app = with_slack(slimm_server::http::router(desk.state.clone())).await;
    let (status, linked) = link(&app, &member.token, who).await;
    assert_eq!(status, StatusCode::OK, "{linked}");
}

/// Who the first words in the old channel are by, once everything has moved.
async fn author(desk: &Desk) -> String {
    import::sweep(&desk.state).await.unwrap();
    desk.said("old-crew").await[0].0.clone()
}

/// The export with every person's workspace changed.
fn stating(desk: &Desk, team: Option<&str>) -> Vec<u8> {
    let mut files = small::export(&desk.at, false);
    let people = files.iter_mut().find(|(name, _)| name == "users.json");
    for person in people.unwrap().1.as_array_mut().unwrap() {
        match team {
            Some(team) => person["team_id"] = json!(team),
            None => _ = person.as_object_mut().unwrap().remove("team_id"),
        }
    }
    small::packed(&files)
}

async fn set(desk: &Desk, sql: &'static str) {
    sqlx::query(sql).execute(&desk.pool).await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_makes_the_copied_messages_the_members_own() {
    let desk = Desk::new("slack-link-claim").await;
    desk.copy(&desk.small(false)).await;
    let (status, mine) = desk.ask(("GET", "/me/claim-request"), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{mine}");
    assert_eq!(mine["claimable_from"], json!(["slack"]));
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
    // The next export finds them.
    desk.copy(&desk.small(false)).await;
    assert_eq!(author(&desk).await, "benjamin");
    assert_eq!(
        desk.count("SELECT COUNT(*) FROM imported_people WHERE display_name = 'Ben Okoro'")
            .await,
        0
    );

    // Whoever links the same account after them finds nothing left.
    desk.state
        .store
        .unlink_account(ben.id, "slack")
        .await
        .unwrap();
    let sam = member(&desk, "sam").await;
    links(&desk, &sam, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
    let numbers = "SELECT COUNT(*) FROM discord_id_overrides WHERE kind = 4";
    assert_eq!(
        desk.count(numbers).await,
        0,
        "bots know nobody by a number of Slack's"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn the_same_id_in_another_workspace_gets_nothing() {
    let desk = Desk::new("slack-link-other").await;
    let early = member(&desk, "early").await;
    links(&desk, &early, ELSEWHERE).await;
    desk.copy(&desk.small(false)).await;
    let late = member(&desk, "late").await;
    desk.state
        .store
        .unlink_account(early.id, "slack")
        .await
        .unwrap();
    links(&desk, &late, ELSEWHERE).await;
    desk.copy(&desk.small(false)).await;
    assert_eq!(author(&desk).await, "Ben Okoro");
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
}

#[tokio::test(flavor = "multi_thread")]
async fn somebody_who_linked_first_is_found_by_the_copy() {
    let desk = Desk::new("slack-link-first").await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    desk.copy(&desk.small(false)).await;
    assert_eq!(author(&desk).await, "benjamin");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_export_that_does_not_say_whose_people_they_are_leaves_it_to_codes() {
    let desk = Desk::new("slack-link-unsaid").await;
    let early = member(&desk, "early").await;
    links(&desk, &early, BEN).await;
    desk.copy(&stating(&desk, None)).await;
    assert_eq!(author(&desk).await, "Ben Okoro");
    // An export that does say cannot make up for it: the two may be of two workspaces.
    desk.copy(&desk.small(false)).await;
    links(&desk, &early, BEN).await;
    assert_eq!(author(&desk).await, "Ben Okoro");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_stops_counting_when_an_export_of_another_workspace_has_that_id() {
    let desk = Desk::new("slack-link-two").await;
    desk.copy(&desk.small(false)).await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
    let proven = "SELECT COUNT(*) FROM discord_people";
    assert_eq!(desk.count(proven).await, 1);
    desk.copy(&stating(&desk, Some("T0OTHER"))).await;
    assert_eq!(desk.count(proven).await, 0);
    assert_eq!(
        author(&desk).await,
        "benjamin",
        "what is theirs stays theirs"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_copy_from_before_links_goes_by_its_server() {
    let desk = Desk::new("slack-link-old").await;
    desk.copy(&desk.small(false)).await;
    let ben = member(&desk, "benjamin").await;
    // Two servers in one Space, and so no telling which of them somebody is from.
    set(
        &desk,
        "UPDATE imported_people SET workspace = NULL, guilds = json_insert(guilds, '$[#]', 5)",
    )
    .await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "Ben Okoro");
    set(
        &desk,
        "UPDATE imported_people SET guilds = json_remove(guilds, '$[1]')",
    )
    .await;
    let other = member(&desk, "other").await;
    links(&desk, &other, ELSEWHERE).await;
    assert_eq!(author(&desk).await, "Ben Okoro");
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_becomes_somebody_who_was_erased_or_banned() {
    let desk = Desk::new("slack-link-gone").await;
    desk.copy(&desk.small(false)).await;
    set(
        &desk,
        "UPDATE imported_people SET is_banned = 1 WHERE display_name = 'ann'",
    )
    .await;
    let ann = member(&desk, "anna").await;
    links(&desk, &ann, ("T0HARBOUR", "U0ANN")).await;
    import::sweep(&desk.state).await.unwrap();
    assert!(
        desk.said("general")
            .await
            .iter()
            .all(|(by, _)| by != "anna")
    );

    let copied: UserId = sqlx::query_scalar("SELECT id FROM users WHERE username = 'ben@slack'")
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    let erase = format!("/discord-import/people/{copied}");
    let (status, answer) = desk.ask(("DELETE", &erase), Value::Null).await;
    assert!(status.is_success(), "{answer}");
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    import::sweep(&desk.state).await.unwrap();
    assert_eq!(desk.said("old-crew").await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_who_leaves_for_good_is_not_copied_again() {
    let desk = Desk::new("slack-link-leave").await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    desk.state.store.delete_account(ben.id).await.unwrap();
    desk.copy(&desk.small(false)).await;
    assert_eq!(desk.said("old-crew").await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_leaves_takes_nobody_of_another_workspace_along() {
    // Before the copy.
    let desk = Desk::new("slack-link-stranger").await;
    let stranger = member(&desk, "stranger").await;
    links(&desk, &stranger, ELSEWHERE).await;
    desk.state.store.delete_account(stranger.id).await.unwrap();
    desk.copy(&desk.small(false)).await;
    assert_eq!(author(&desk).await, "Ben Okoro");

    // And after it.
    let late = member(&desk, "late").await;
    links(&desk, &late, ("T0THIRD", "U0BEN")).await;
    desk.state.store.delete_account(late.id).await.unwrap();
    assert_eq!(author(&desk).await, "Ben Okoro");
    desk.copy(&desk.small(false)).await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_left_stays_out_of_an_export_that_does_not_say_whose_people_they_are() {
    let desk = Desk::new("slack-link-leave-unsaid").await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    desk.state.store.delete_account(ben.id).await.unwrap();
    desk.copy(&stating(&desk, None)).await;
    assert_eq!(desk.said("old-crew").await, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_to_somebody_else_has_to_go_first() {
    let desk = Desk::new("slack-link-other").await;
    desk.copy(&desk.small(false)).await;
    let sam = member(&desk, "sam").await;
    let copied: UserId = sqlx::query_scalar("SELECT id FROM users WHERE username = 'ben@slack'")
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    let asks = async || {
        let body = json!({ "person_id": copied.to_string() });
        let (status, why) = desk
            .ask_as(&sam.token, ("POST", "/me/claim-request"), body)
            .await;
        (status, why.to_string())
    };
    let somebody = ("T0OTHER", "U0SAM");
    links(&desk, &sam, somebody).await;
    let (status, why) = asks().await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert!(why.contains("unlink it first"), "{why}");
    let unlink = ("DELETE", "/me/links/slack");
    let (status, _) = desk.ask_as(&sam.token, unlink, Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(asks().await.0, StatusCode::OK);

    // Linked while the request waits, which the administrator hears of.
    links(&desk, &sam, somebody).await;
    let list = ("GET", "/claim-requests");
    let (_, waiting) = desk.ask_as(&desk.token, list, Value::Null).await;
    let request = waiting["people"][0]["requests"][0]["id"].as_str().unwrap();
    let answer = format!("/claim-requests/{request}/answer");
    let yes = async || {
        let body = json!({ "accept": true });
        let answered = desk.ask_as(&desk.token, ("POST", &answer), body).await;
        (answered.0, answered.1.to_string())
    };
    let (status, why) = yes().await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert!(why.contains("they have to unlink it first"), "{why}");
    desk.ask_as(&sam.token, unlink, Value::Null).await;
    assert_eq!(yes().await.0, StatusCode::OK);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_is_told_of_the_workspace_and_of_what_became_theirs() {
    let desk = Desk::new("slack-link-told").await;
    desk.copy(&desk.small(false)).await;
    let ben = member(&desk, "benjamin").await;
    let place = async || {
        let asked = ("GET", "/me/claim-request");
        let (_, mine) = desk.ask_as(&ben.token, asked, Value::Null).await;
        mine["copied_from"][0].clone()
    };
    let before = place().await;
    assert_eq!(before["service"], "slack", "{before}");
    assert_eq!(before["claimed"], Value::Null, "{before}");
    links(&desk, &ben, BEN).await;
    let after = place().await;
    assert!(after["claimed"]["messages"].as_i64() > Some(0), "{after}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_guest_who_linked_first_gets_it_with_their_password() {
    let desk = Desk::new("slack-link-guest").await;
    let ben = member(&desk, "benjamin").await;
    sqlx::query("INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, ?, ?)")
        .bind(ben.id)
        .bind(1_i64)
        .bind(1_i64)
        .execute(&desk.pool)
        .await
        .unwrap();
    links(&desk, &ben, BEN).await;
    desk.copy(&desk.small(false)).await;
    assert_eq!(author(&desk).await, "Ben Okoro");
    let password = json!({ "password": "correct-horse-battery" });
    let (status, why) = desk
        .ask_as(&ben.token, ("POST", "/account/keep"), password)
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
    assert_eq!(author(&desk).await, "benjamin");
}

async fn put_out(desk: &Desk, who: UserId) {
    let path = format!("/members/{who}/removal");
    let (status, why) = desk.ask(("PUT", &path), Value::Null).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{why}");
}

async fn held(desk: &Desk, who: &Member) -> i64 {
    import::sweep(&desk.state).await.unwrap();
    sqlx::query_scalar("SELECT COUNT(*) FROM discord_members WHERE user_id = ?")
        .bind(who.id)
        .fetch_one(&desk.pool)
        .await
        .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_later_export_gives_somebody_put_out_to_nobody() {
    let desk = Desk::new("slack-link-later-out").await;
    desk.copy(&desk.small(false)).await;
    let copied: UserId = sqlx::query_scalar("SELECT id FROM users WHERE username = 'ben@slack'")
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    put_out(&desk, copied).await;
    let other = member(&desk, "other").await;
    links(&desk, &other, BEN).await;
    desk.copy(&desk.small(false)).await;
    assert_eq!(held(&desk, &other).await, 0);
    assert_eq!(author(&desk).await, "Ben Okoro");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_stays_who_they_are_in_slack_when_they_could_no_longer_become_them() {
    let desk = Desk::new("slack-link-already").await;
    desk.copy(&desk.small(false)).await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
    set(
        &desk,
        "INSERT INTO trial_accounts (user_id, created_at, last_seen_at)
         SELECT id, 1, 1 FROM users WHERE username = 'benjamin'",
    )
    .await;
    desk.copy(&desk.small(false)).await;
    let split = "SELECT COUNT(*) FROM imported_people WHERE display_name = 'Ben Okoro'";
    assert_eq!(desk.count(split).await, 0);
}

async fn take_out(desk: &Desk) {
    let body = json!({ "guild_name": "Harbour" });
    let (status, answer) = desk.ask(("POST", "/discord-import/removal"), body).await;
    assert_eq!(status, StatusCode::ACCEPTED, "{answer}");
    let open = "SELECT COUNT(*) FROM discord_removals WHERE finished_at IS NULL";
    let began = std::time::Instant::now();
    while desk.count(open).await > 0 {
        assert!(began.elapsed().as_secs() < 60, "still removing");
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn taking_the_export_out_again_keeps_a_ban_on_the_copied_account() {
    let desk = Desk::new("slack-link-copied-ban").await;
    desk.copy(&desk.small(false)).await;
    let copied: UserId = sqlx::query_scalar("SELECT id FROM users WHERE username = 'ben@slack'")
        .fetch_one(&desk.pool)
        .await
        .unwrap();
    put_out(&desk, copied).await;
    take_out(&desk).await;
    let other = member(&desk, "other").await;
    links(&desk, &other, BEN).await;
    desk.copy(&desk.small(false)).await;
    assert_eq!(held(&desk, &other).await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn taking_the_export_out_again_forgets_nobody_who_was_put_out() {
    let desk = Desk::new("slack-link-removal-ban").await;
    desk.copy(&desk.small(false)).await;
    let ben = member(&desk, "benjamin").await;
    links(&desk, &ben, BEN).await;
    assert_eq!(author(&desk).await, "benjamin");
    put_out(&desk, ben.id).await;
    take_out(&desk).await;
    let store = &desk.state.store;
    store.unlink_account(ben.id, "slack").await.unwrap();
    let other = member(&desk, "other").await;
    links(&desk, &other, BEN).await;
    desk.copy(&desk.small(false)).await;
    assert_eq!(held(&desk, &other).await, 0);
}
