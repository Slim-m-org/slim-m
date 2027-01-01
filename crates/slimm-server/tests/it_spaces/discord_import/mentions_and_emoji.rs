// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whom a copied message means stays right when the emoji around the name are mended later.

use std::collections::HashSet;

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_discord::ids::Kind;
use slimm_server::discord::import::Options;
use slimm_server::ids::UserId;
use uuid::Uuid;

use super::api::ask;
use super::claims::link_only;
use super::elsewhere::{Copied, GONE, STILL, says};
use super::erase::erased;

/// Its text, and the pieces of it that mean `who`.
async fn read(it: &Copied, message: u64, who: Uuid) -> (String, Vec<String>) {
    let channel = it.side.id(Kind::Channel, it.channel).await;
    let path = format!("/channels/{channel}/messages/{}", it.here(message).await);
    let (status, shown) = ask(&it.side, &it.token, ("GET", &path), Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{shown}");
    let text = shown["content"].as_str().unwrap().to_owned();
    let units: Vec<u16> = text.encode_utf16().collect();
    let meant = shown["copied_mentions"].as_array().cloned();
    let pieces = meant.unwrap_or_default().into_iter().map(|one| {
        assert_eq!(one["user_id"], json!(who));
        let length = one["text"].as_str().unwrap().encode_utf16().count();
        let start = one["start"].as_u64().unwrap() as usize;
        let there = String::from_utf16(&units[start..start + length]).unwrap();
        assert_eq!(one["text"], there);
        there
    });
    let pieces = pieces.collect();
    (text, pieces)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_name_between_mended_emoji_is_still_that_person() {
    let (it, ids) = Copied::before("mentions-emoji", &[says("later")]).await;
    let person = it.side.fake.world().people.id(5);
    let text = format!("<:Party_0:{STILL}> \u{1F600} <@{person}> <:old_one:{GONE}> <@{person}>");
    it.side.fake.change(ids[0], says(&text));
    let faults = it.side.fake.faults();
    faults.change(|plan| plan.gone_pictures = HashSet::from([GONE]));
    it.side.copy(Options::default()).await;
    let who = it.side.id(Kind::User, person).await;
    let (new, meant) = read(&it, ids[0], who).await;
    assert_eq!(meant.len(), 2, "{new}");

    let party = it.name(STILL).await;
    let old = new
        .replace(&party, ":Party_0:")
        .replace("\\:old\\_one\\:", ":old_one:");
    assert_ne!(old, new);
    it.as_before(&[(ids[0], &old)]).await;
    assert_eq!(read(&it, ids[0], who).await, (old, meant.clone()));
    it.mend().await;
    // Known no more, the emoji got another name here.
    let again = it.name(STILL).await;
    let new = new.replace(&party, &again);
    assert_eq!(read(&it, ids[0], who).await, (new, meant.clone()));

    let user = UserId(who);
    erased(&it.side, user).await;
    let (left, nobody) = read(&it, ids[0], who).await;
    assert!(nobody.is_empty(), "{left}");
    assert!(!left.contains(&meant[0]) && left.contains(&again), "{left}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_name_does_not_say_who_waits_to_be_let_in() {
    let (it, ids) = Copied::before("mentions-waiting", &[says("later")]).await;
    let person = it.side.fake.world().people.id(5);
    let said = says(&format!("ask <@{person}>"));
    it.side.fake.change(ids[0], said);
    it.side.copy(Options::default()).await;
    let copied = it.side.id(Kind::User, person).await;
    let robin = it.side.state.store.create_user("robin", "Robin").await;
    let robin = robin.unwrap().id;
    link_only(&it.side, robin, person as i64).await;
    let (_, meant) = read(&it, ids[0], robin.0).await;
    assert_eq!(meant.len(), 1, "the control");

    sqlx::query("INSERT INTO pending_members (user_id, since, approval_due) VALUES (?, 1, 1)")
        .bind(robin)
        .execute(&it.side.pool)
        .await
        .unwrap();
    let (_, meant) = read(&it, ids[0], copied).await;
    assert_eq!(meant.len(), 1);
}
