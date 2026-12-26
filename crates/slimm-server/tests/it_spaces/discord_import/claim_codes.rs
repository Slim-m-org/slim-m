// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Codes that an administrator hands out to whoever cannot link their Discord account.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_server::discord::import::{self, Options};
use slimm_server::ids::{RoleId, UserId};
use slimm_server::permissions::Permissions;

use super::api::ask;
use super::claims::{busiest, copied, links, number, until, written_by};
use super::world::{Side, linked};
use crate::support::overwrite_harness::KNOWN_PASSWORD;

const LOOK: (&str, &str) = ("POST", "/me/discord-claim/preview");
const CLAIM: (&str, &str) = ("POST", "/me/discord-claim");

pub(super) struct Desk {
    pub(super) side: Side,
    pub(super) owner: String,
    pub(super) discord: i64,
    pub(super) person: UserId,
    pub(super) messages: i64,
}

impl Desk {
    pub(super) async fn new(prefix: &str) -> Self {
        let side = copied(prefix).await;
        let store = &side.state.store;
        let owner = store.open_session(side.admin, "cli").await.unwrap();
        knows_password(&side, side.admin).await;
        let (discord, person, messages) = busiest(&side).await;
        Self {
            owner: owner.access_token,
            side,
            discord,
            person,
            messages,
        }
    }

    async fn issue(&self, by: &str, person: UserId) -> (StatusCode, Value) {
        let path = format!("/discord-import/people/{person}/claim-code");
        let body = json!({ "password": KNOWN_PASSWORD });
        ask(&self.side, by, ("POST", &path), body).await
    }

    async fn code(&self) -> String {
        let (status, issued) = self.issue(&self.owner, self.person).await;
        assert_eq!(status, StatusCode::OK, "{issued}");
        issued["code"].as_str().unwrap().to_owned()
    }

    pub(super) async fn member(&self, name: &str) -> (UserId, String) {
        let store = &self.side.state.store;
        let id = store.create_user(name, name).await.unwrap().id;
        let session = store.open_session(id, "cli").await.unwrap();
        (id, session.access_token)
    }

    /// Not the owner, and with one role at this height.
    pub(super) async fn administrator(&self, name: &str, position: i64) -> (UserId, String) {
        let (id, token) = self.member(name).await;
        knows_password(&self.side, id).await;
        let store = &self.side.state.store;
        let rights = Permissions::ADMINISTRATOR;
        let role = store.create_role(name, rights, false).await.unwrap();
        sqlx::query("UPDATE roles SET position = ? WHERE id = ?")
            .bind(position)
            .bind(role)
            .execute(&self.side.pool)
            .await
            .unwrap();
        store.assign_role(id, role).await.unwrap();
        (id, token)
    }

    async fn tries(&self, token: &str, route: (&str, &str), code: &str) -> (StatusCode, Value) {
        ask(&self.side, token, route, json!({ "code": code })).await
    }

    /// Neither looking at it nor using it tells a stranger more than a made-up code does.
    async fn is_dead(&self, name: &str, code: &str) {
        let (_, token) = self.member(name).await;
        let made_up = self.tries(&token, LOOK, "AAAAA-AAAAA").await;
        assert_eq!(made_up.0, StatusCode::NOT_FOUND);
        for route in [LOOK, CLAIM] {
            assert_eq!(self.tries(&token, route, code).await, made_up, "{name}");
        }
    }

    pub(super) async fn run(&self, sql: &'static str, id: UserId) {
        let done = sqlx::query(sql).bind(id).execute(&self.side.pool).await;
        assert_eq!(done.unwrap().rows_affected(), 1, "{sql}");
    }
}

async fn knows_password(side: &Side, user: UserId) {
    let hash = side.state.auth.hash_password(KNOWN_PASSWORD.to_owned());
    sqlx::query("UPDATE users SET password_hash = ? WHERE id = ?")
        .bind(hash.await.unwrap())
        .bind(user)
        .execute(&side.pool)
        .await
        .unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_makes_a_member_the_person_who_was_copied() {
    let desk = Desk::new("import-code").await;
    let side = &desk.side;
    let code = desk.code().await;
    let stored = side
        .count("SELECT COUNT(*) FROM discord_claim_codes WHERE length(code_hash) = 64")
        .await;
    assert_eq!(stored, 1, "only a hash is kept");

    let (robin, token) = desk.member("robin").await;
    // Looked at twice, in the way somebody types it.
    let typed = format!(" {}-{} ", &code[..5], code[5..].to_lowercase());
    for _ in 0..2 {
        let (status, seen) = desk.tries(&token, LOOK, &typed).await;
        assert_eq!(status, StatusCode::OK, "{seen}");
        assert_eq!(seen["user_id"], json!(desk.person.to_string()));
        assert_eq!(seen["messages"], json!(desk.messages));
    }
    assert_eq!(written_by(side, robin).await, 0);
    let (status, got) = desk.tries(&token, CLAIM, &typed).await;
    assert_eq!(status, StatusCode::OK, "{got}");
    assert_eq!(got["messages"], json!(desk.messages));
    until(async || written_by(side, robin).await == desk.messages).await;
    assert_eq!(written_by(side, desk.person).await, 0);
    assert_eq!(number(side, robin).await, desk.discord);
    let (status, _) = desk.tries(&token, CLAIM, &code).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "it works once");
    assert_eq!(
        desk.issue(&desk.owner, desk.person).await.0,
        StatusCode::CONFLICT
    );

    let history = ("GET", "/reports/history?limit=60");
    let (_, log) = ask(side, &desk.owner, history, Value::Null).await;
    let person = json!(desk.person.to_string());
    for (action, actor) in [
        ("discord_claim_code_issue", side.admin),
        ("discord_claim", robin),
    ] {
        let mut entries = log.as_array().unwrap().iter();
        assert!(
            entries.any(|e| e["action"] == action
                && e["subject_id"] == person
                && e["actor_id"] == json!(actor.to_string())),
            "{action}: {log}"
        );
    }
    assert!(!log.to_string().contains(&code));

    // What they say on Discord from now on is theirs here as well.
    let general = side.fake.world().channels[6].id;
    let who = (0..40).find(|n| side.fake.world().people.id(*n) == desk.discord as u64);
    let before = written_by(side, robin).await;
    side.fake.say(general, who.unwrap(), "still me");
    side.copy(Options::default()).await;
    assert_eq!(written_by(side, robin).await, before + 1);
    assert_eq!(written_by(side, desk.person).await, 0);
    side.assert_same().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn no_code_is_made_for_programs_banned_people_or_by_somebody_too_low() {
    let desk = Desk::new("import-code-issue").await;
    let side = &desk.side;
    let of = async |sql| {
        let found = sqlx::query_scalar::<_, UserId>(sql).fetch_one(&side.pool);
        found.await.unwrap()
    };
    let hook = of("SELECT user_id FROM imported_people WHERE is_webhook = 1 LIMIT 1").await;
    let bot = of("SELECT user_id FROM imported_people WHERE is_bot = 1 LIMIT 1").await;
    let banned = of("SELECT user_id FROM imported_people WHERE is_banned = 1 LIMIT 1").await;
    for (person, wanted) in [
        (hook, StatusCode::CONFLICT),
        (bot, StatusCode::CONFLICT),
        (banned, StatusCode::CONFLICT),
        (side.admin, StatusCode::NOT_FOUND),
    ] {
        assert_eq!(desk.issue(&desk.owner, person).await.0, wanted);
    }
    let path = format!("/discord-import/people/{}/claim-code", desk.person);
    let wrong = json!({ "password": "something else" });
    let (status, _) = ask(side, &desk.owner, ("POST", &path), wrong).await;
    assert_eq!(status, StatusCode::FORBIDDEN);

    // Under the one role the person would get.
    let (_, token) = desk.administrator("low", 0).await;
    let plain = side.fake.world().roles[1];
    let above = side.id(Kind::Role, plain).await;
    for sql in [
        "UPDATE roles SET permissions = 0, position = 5 WHERE id = ?",
        "DELETE FROM channel_overwrites WHERE target_id = ?",
        "DELETE FROM category_overwrites WHERE target_id = ?",
    ] {
        let done = sqlx::query(sql).bind(above).execute(&side.pool).await;
        done.unwrap();
    }
    sqlx::query("UPDATE imported_people SET roles = json_array(?) WHERE user_id = ?")
        .bind(plain as i64)
        .bind(desk.person)
        .execute(&side.pool)
        .await
        .unwrap();
    let (status, refused) = desk.issue(&token, desk.person).await;
    assert_eq!(
        (status, &refused["code"]),
        (StatusCode::FORBIDDEN, &json!("role_hierarchy")),
        "{refused}"
    );
    desk.run(
        "UPDATE imported_people SET roles = '[]' WHERE user_id = ?",
        desk.person,
    )
    .await;
    assert_eq!(desk.issue(&token, desk.person).await.0, StatusCode::OK);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_is_for_a_person_who_is_nobody_else_from_discord() {
    let desk = Desk::new("import-code-whom").await;
    let side = &desk.side;
    let code = desk.code().await;
    let (bot, bot_token) = desk.member("robot").await;
    desk.run("UPDATE users SET is_bot = 1 WHERE id = ?", bot)
        .await;
    let (trial, trial_token) = desk.member("trial").await;
    desk.run(
        "INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, 1, 1)",
        trial,
    )
    .await;
    let other = linked(side, "other", 4_242_424_242_424).await;
    let session = side.state.store.open_session(other, "cli").await.unwrap();
    for (token, wanted) in [
        (&bot_token, StatusCode::FORBIDDEN),
        (&trial_token, StatusCode::FORBIDDEN),
        (&session.access_token, StatusCode::CONFLICT),
    ] {
        for route in [LOOK, CLAIM] {
            assert_eq!(desk.tries(token, route, &code).await.0, wanted);
        }
    }
    let (_, robin) = desk.member("robin").await;
    assert_eq!(desk.tries(&robin, CLAIM, &code).await.0, StatusCode::OK);
    let (_, second, _) = busiest(side).await;
    let (_, issued) = desk.issue(&desk.owner, second).await;
    let code = issued["code"].as_str().unwrap();
    let (status, _) = desk.tries(&robin, CLAIM, code).await;
    assert_eq!(status, StatusCode::CONFLICT, "one person each");
    let (_, sam) = desk.member("sam").await;
    assert_eq!(desk.tries(&sam, CLAIM, code).await.0, StatusCode::OK);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_dies_with_time_its_maker_and_a_newer_one() {
    let desk = Desk::new("import-code-dead").await;
    let first = desk.code().await;
    // One from before codes lasted longer keeps the end it was given.
    let hour = "UPDATE discord_claim_codes SET expires_at = unixepoch() * 1000 + 3600000 WHERE imported_id = ?";
    desk.run(hour, desk.person).await;
    let (_, token) = desk.member("early").await;
    assert_eq!(desk.tries(&token, LOOK, &first).await.0, StatusCode::OK);
    let end = "SELECT (expires_at - unixepoch() * 1000 + 60000) / 3600000 FROM discord_claim_codes";
    assert_eq!(desk.side.count(end).await, 1);
    let second = desk.code().await;
    assert_eq!(desk.side.count(end).await, 72, "three days");
    desk.is_dead("a", &first).await;
    let (_, token) = desk.member("b").await;
    assert_eq!(desk.tries(&token, LOOK, &second).await.0, StatusCode::OK);

    // It is as good as whoever made it, who is no administrator any more.
    let (deputy, by) = desk.administrator("deputy", 1000).await;
    let (_, issued) = desk.issue(&by, desk.person).await;
    let third = issued["code"].as_str().unwrap();
    assert_eq!(desk.tries(&token, LOOK, third).await.0, StatusCode::OK);
    let demote = "DELETE FROM member_roles WHERE user_id = ?";
    desk.run(demote, deputy).await;
    desk.is_dead("c", third).await;

    let fourth = desk.code().await;
    let late = "UPDATE discord_claim_codes SET expires_at = 1 WHERE imported_id = ?";
    desk.run(late, desk.person).await;
    desk.is_dead("d", &fourth).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_dies_when_the_person_links_is_erased_or_banned() {
    let desk = Desk::new("import-code-gone").await;
    let side = &desk.side;
    let code = desk.code().await;
    let robin = side.state.store.create_user("robin", "Robin").await;
    links(side, robin.unwrap().id, desk.discord).await;
    desk.is_dead("a", &code).await;

    let (_, second, _) = busiest(side).await;
    let (_, issued) = desk.issue(&desk.owner, second).await;
    let ban = "UPDATE imported_people SET is_banned = 1 WHERE user_id = ?";
    desk.run(ban, second).await;
    desk.is_dead("b", issued["code"].as_str().unwrap()).await;

    let (_, third, _) = busiest(side).await;
    let (_, issued) = desk.issue(&desk.owner, third).await;
    // Before anything is deleted, so that nobody takes over what is going.
    assert!(import::erase(&side.state, third).await.unwrap());
    desk.is_dead("c", issued["code"].as_str().unwrap()).await;
    let (status, _) = desk.issue(&desk.owner, third).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_dies_when_the_copy_is_taken_out() {
    let desk = Desk::new("import-code-removed").await;
    let side = &desk.side;
    let code = desk.code().await;
    let name: String = sqlx::query_scalar("SELECT guild_name FROM discord_imports LIMIT 1")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    let imports = side.imports();
    imports
        .remove(&side.state, side.admin, &name)
        .await
        .unwrap();
    let left = side.count("SELECT COUNT(*) FROM discord_claim_codes").await;
    assert_eq!(left, 0);
    desk.is_dead("a", &code).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_has_few_tries_for_both_together() {
    let desk = Desk::new("import-code-tries").await;
    let code = desk.code().await;
    let (_, token) = desk.member("robin").await;
    let mut answers = Vec::new();
    for n in 0..9 {
        let route = if n % 2 == 0 { LOOK } else { CLAIM };
        answers.push(desk.tries(&token, route, "AAAAA").await.0);
    }
    assert_eq!(answers[..8], [StatusCode::NOT_FOUND; 8]);
    assert_eq!(answers[8], StatusCode::TOO_MANY_REQUESTS);
    // Not even with the right one.
    let (status, _) = desk.tries(&token, CLAIM, &code).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_links_the_account_later_gets_what_is_new() {
    let desk = Desk::new("import-code-link").await;
    let side = &desk.side;
    let code = desk.code().await;
    let (robin, token) = desk.member("robin").await;
    assert_eq!(desk.tries(&token, CLAIM, &code).await.0, StatusCode::OK);
    until(async || written_by(side, robin).await == desk.messages).await;
    let sam = side.state.store.create_user("sam", "Sam").await.unwrap().id;
    links(side, sam, desk.discord).await;
    let general = side.fake.world().channels[6].id;
    let who = (0..40).find(|n| side.fake.world().people.id(*n) == desk.discord as u64);
    side.fake.say(general, who.unwrap(), "it was me all along");
    side.copy(Options::default()).await;
    assert_eq!(written_by(side, robin).await, desk.messages);
    assert_eq!(written_by(side, sam).await, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_member_who_came_by_a_code_and_leaves_is_not_copied_again() {
    let desk = Desk::new("import-code-leave").await;
    let side = &desk.side;
    let code = desk.code().await;
    let (robin, token) = desk.member("robin").await;
    assert_eq!(desk.tries(&token, CLAIM, &code).await.0, StatusCode::OK);
    until(async || written_by(side, robin).await == desk.messages).await;
    side.state.store.delete_account(robin).await.unwrap();
    side.copy(Options::default()).await;
    let back: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM imported_people WHERE snowflake = ?")
        .bind(desk.discord)
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(back, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_code_gives_no_role_that_is_above_its_maker_by_now() {
    let desk = Desk::new("import-code-rank").await;
    let side = &desk.side;
    let (_, by) = desk.administrator("deputy", 500).await;
    let plain = side.fake.world().roles[1];
    let role = side.id(Kind::Role, plain).await;
    let moves = async |sql| {
        let done = sqlx::query(sql).bind(role).execute(&side.pool).await;
        done.unwrap();
    };
    moves("UPDATE roles SET permissions = 0, position = 5 WHERE id = ?").await;
    moves("DELETE FROM channel_overwrites WHERE target_id = ?").await;
    moves("DELETE FROM category_overwrites WHERE target_id = ?").await;
    sqlx::query("UPDATE imported_people SET roles = json_array(?) WHERE user_id = ?")
        .bind(plain as i64)
        .bind(desk.person)
        .execute(&side.pool)
        .await
        .unwrap();
    let (status, issued) = desk.issue(&by, desk.person).await;
    assert_eq!(status, StatusCode::OK, "{issued}");
    let code = issued["code"].as_str().unwrap();
    moves("UPDATE roles SET position = 900 WHERE id = ?").await;
    desk.is_dead("a", code).await;
    // Below them again, it gives the role.
    moves("UPDATE roles SET position = 499 WHERE id = ?").await;
    let (robin, token) = desk.member("robin").await;
    assert_eq!(desk.tries(&token, CLAIM, code).await.0, StatusCode::OK);
    let holders = side.state.store.members_with_role(RoleId(role)).await;
    assert!(holders.unwrap().contains(&robin));
}

#[tokio::test(flavor = "multi_thread")]
async fn no_code_is_made_while_the_copy_is_taken_out_or_for_somebody_who_goes() {
    let desk = Desk::new("import-code-going").await;
    let side = &desk.side;
    let made = "INSERT INTO discord_removals (id, guild_id, guild_name, started_at) SELECT 1, guild_id, guild_name, 1 FROM discord_imports";
    sqlx::query(made).execute(&side.pool).await.unwrap();
    let (status, _) = desk.issue(&desk.owner, desk.person).await;
    assert_eq!(status, StatusCode::CONFLICT);
    sqlx::query("DELETE FROM discord_removals")
        .execute(&side.pool)
        .await
        .unwrap();
    desk.code().await;

    // Their words are still here right after they asked, and would go to whoever has a code.
    let store = &side.state.store;
    let blocks = "INSERT INTO imported_people_blocked (tag, created_at) VALUES (?, 1)";
    sqlx::query(blocks)
        .bind(tag(&side.key().await, desk.discord as u64))
        .execute(&side.pool)
        .await
        .unwrap();
    let (status, _) = desk.issue(&desk.owner, desk.person).await;
    assert_eq!(status, StatusCode::NOT_FOUND);
    assert!(store.user_profile(desk.person).await.unwrap().is_some());
}

/// How somebody who asked to be left out is remembered.
fn tag(key: &[u8; 32], id: u64) -> Vec<u8> {
    use hmac::Mac;
    let mut mac = hmac::Hmac::<sha2::Sha256>::new_from_slice(key).unwrap();
    mac.update(b"blocked-person");
    mac.update(&id.to_be_bytes());
    mac.finalize().into_bytes().to_vec()
}

/// Such a code hands an account over, so a session that ended while it waited gets none.
#[tokio::test(flavor = "multi_thread")]
async fn a_session_that_ends_before_the_write_issues_no_code() {
    let desk = Desk::new("import-code-session").await;
    // A token's first use is itself a write, which would wait before anything is judged.
    let look = ("GET", "/discord-import");
    assert_eq!(
        ask(&desk.side, &desk.owner, look, json!(null)).await.0,
        StatusCode::OK
    );
    let mut held = desk.side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let signed_out = async {
        tokio::time::sleep(std::time::Duration::from_millis(400)).await;
        sqlx::query("UPDATE sessions SET revoked_at = 1 WHERE user_id = ?")
            .bind(desk.side.admin)
            .execute(&mut *held)
            .await
            .unwrap();
        held.commit().await.unwrap();
    };
    let (said, ()) = tokio::join!(desk.issue(&desk.owner, desk.person), signed_out);
    assert_eq!(said.0, StatusCode::UNAUTHORIZED, "{}", said.1);
    let codes = desk.side.count("SELECT COUNT(*) FROM discord_claim_codes");
    assert_eq!(codes.await, 0);
}
