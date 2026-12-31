// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copying a small made-up Discord server, through every state its screen shows.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::{Fake, Limits, Spec, World, serve};
use slimm_fake_slack::small;
use slimm_server::discord::import::{Imports, SourceConfig};
use slimm_server::discord::link::Links;

use super::text;
use crate::response_contract::world::{Contract, Payload};

pub(crate) async fn discord_import_calls(c: &mut Contract, root: &str) {
    let spec = Spec {
        messages: 300,
        people: 20,
        files: false,
        ..Spec::default()
    };
    let limits = Limits {
        off: true,
        ..Limits::default()
    };
    let (base, fake) = serve(World::new(spec), limits, 3600).await.unwrap();
    c.state.discord_imports = Imports::known_as(
        SourceConfig {
            api: format!("{base}/api/v10"),
            cdn: format!("{base}/cdn"),
            media: format!("{base}/media"),
            file_origins: vec![base],
            per_second: 5000,
            only_guild: None,
            ..SourceConfig::default()
        },
        Some("https://space.example".to_owned()),
    );
    let begin = json!({ "token": TOKEN });
    c.json(
        "beginDiscordImport",
        "POST",
        "/discord-import",
        root,
        begin.clone(),
    )
    .await;
    let refused = "UPDATE discord_imports SET token = NULL, problem_code = 'token_refused'";
    sqlx::query(refused).execute(&c.pool).await.unwrap();
    c.json(
        "giveDiscordImportToken",
        "POST",
        "/discord-import/token",
        root,
        begin.clone(),
    )
    .await;
    let waiting = c
        .bare(
            "renewDiscordImportCode",
            "POST",
            "/discord-import/code",
            root,
        )
        .await;
    assert!(waiting.is_object(), "{:#?}", c.problems());
    agree(&fake, &text(&waiting, "code")).await;
    until(c, root, "ready").await;
    c.get(
        "listDiscordImportChannels",
        "/discord-import/channels",
        root,
    )
    .await;
    fake.faults().change(|plan| plan.latency_ms = 50);
    let options = json!({ "options": { "identity": false, "avatars": false } });
    c.json(
        "startDiscordImport",
        "POST",
        "/discord-import/start",
        root,
        options,
    )
    .await;
    c.bare("pauseDiscordImport", "POST", "/discord-import/pause", root)
        .await;
    fake.faults().change(|plan| plan.latency_ms = 0);
    c.json(
        "startDiscordImport",
        "POST",
        "/discord-import/start",
        root,
        json!({}),
    )
    .await;
    until(c, root, "done").await;
    let found = c
        .get("listImportedPeople", "/imported-people?limit=3", root)
        .await;
    assert_eq!(found.as_array().map(Vec::len), Some(3), "{found}");
    discord_link_calls(c, root, &fake).await;
    c.json(
        "setDiscordImportNames",
        "PUT",
        "/discord-import/names",
        root,
        json!({ "shown": true }),
    )
    .await;
    let person: uuid::Uuid = sqlx::query_scalar("SELECT user_id FROM imported_people LIMIT 1")
        .fetch_one(&c.pool)
        .await
        .unwrap();
    ask_to_be_somebody(c, root).await;
    claim_somebody(c, root).await;
    c.bare(
        "eraseDiscordImportPerson",
        "DELETE",
        &format!("/discord-import/people/{person}"),
        root,
    )
    .await;
    c.json("beginDiscordImport", "POST", "/discord-import", root, begin)
        .await;
    c.bare("cancelDiscordImport", "DELETE", "/discord-import", root)
        .await;
    let shown = c.get("getDiscordImport", "/discord-import", root).await;
    assert_eq!(shown["removal"], Value::Null);
    let name = text(&shown["copied"], "guild_name");
    keep_a_channel_that_is_gone(c, root).await;
    c.json(
        "removeDiscordImport",
        "POST",
        "/discord-import/removal",
        root,
        json!({ "guild_name": name }),
    )
    .await;
    for _ in 0..1200 {
        let shown = c.get("getDiscordImport", "/discord-import", root).await;
        if shown["removal"]["finished_at"].is_number() {
            return an_export_arrives(c, root).await;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the copy was never removed");
}

/// The file of a small made-up Slack workspace, until its preview can be seen.
async fn an_export_arrives(c: &mut Contract, root: &str) {
    let zip = small::packed(&small::export("https://files.example", true));
    let begin = json!({ "file_name": "Harbour Slack export.zip", "size": zip.len() });
    c.json("beginSlackImport", "POST", "/slack-import", root, begin)
        .await;
    c.call(
        "sendSlackImportPart",
        "PUT",
        "/slack-import/file?offset=0",
        Some(root),
        Payload::Bytes(zip),
    )
    .await;
    let read = until(c, root, "ready").await;
    assert_eq!(read["import"]["export"]["preview"]["direct"], 2, "{read}");
}

/// The copied server's two-way link, through every state as well.
async fn discord_link_calls(c: &mut Contract, root: &str, fake: &Fake) {
    c.state.discord_links = Links::beside(&c.state.discord_imports);
    let begin = json!({ "token": TOKEN });
    c.json("beginDiscordLink", "POST", "/discord-link", root, begin)
        .await;
    let waiting = c
        .bare("renewDiscordLinkCode", "POST", "/discord-link/code", root)
        .await;
    agree(fake, &text(&waiting, "code")).await;
    // It begins by itself once the owner agreed.
    until_link(c, root, |link| link["live"] == true).await;
    c.bare("pauseDiscordLink", "POST", "/discord-link/pause", root)
        .await;
    let options = json!({ "follow_bans": true });
    c.json(
        "setDiscordLinkOptions",
        "PUT",
        "/discord-link/options",
        root,
        options,
    )
    .await;
    c.bare("runDiscordLink", "POST", "/discord-link/start", root)
        .await;
    let live = until_link(c, root, |link| link["live"] == true).await;
    let channel = text(&live["channels"][0], "channel_id");
    c.json(
        "setDiscordLinkChannel",
        "PUT",
        &format!("/discord-link/channels/{channel}"),
        root,
        json!({ "mode": "in" }),
    )
    .await;
    c.json(
        "releaseDiscordLinkDeletes",
        "POST",
        "/discord-link/deletes",
        root,
        json!({ "from": "discord" }),
    )
    .await;
    let aside = set_one_aside(c).await;
    let path = format!("/discord-link/aside/{aside}");
    c.bare("dismissDiscordLinkMessage", "DELETE", &path, root)
        .await;
    c.bare("stopDiscordLink", "DELETE", "/discord-link", root)
        .await;
}

/// A mark that Discord refused again and again, on any message of a linked channel.
async fn set_one_aside(c: &Contract) -> uuid::Uuid {
    sqlx::query_scalar(
        "INSERT INTO discord_link_outbox (message_id, line, channel_id, not_before, why)
         SELECT m.id, 'marks', m.channel_id, 8000000000000000000, 'refused'
           FROM messages m JOIN discord_link_channels c ON c.channel_id = m.channel_id
          WHERE m.deleted_at IS NULL LIMIT 1 RETURNING message_id",
    )
    .fetch_one(&c.pool)
    .await
    .unwrap()
}

async fn until_link(c: &mut Contract, root: &str, what: impl Fn(&Value) -> bool) -> Value {
    for _ in 0..600 {
        let shown = c.get("getDiscordLink", "/discord-link", root).await;
        if what(&shown["link"]) {
            return shown["link"].clone();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the link never came that far");
}

/// Asks about a copied channel the way a later copy does, and has it kept.
async fn keep_a_channel_that_is_gone(c: &mut Contract, root: &str) {
    sqlx::query(
        "INSERT INTO discord_gone (channel, guild_id, is_deleted, messages, up_to)
         SELECT snowflake, guild_id, 1, copied, 0 FROM discord_channels WHERE channel_id IS NOT NULL LIMIT 1",
    )
    .execute(&c.pool)
    .await
    .unwrap();
    let shown = c.get("getDiscordImport", "/discord-import", root).await;
    let channel = text(&shown["gone"][0], "channel_id");
    c.json(
        "answerDiscordImportGone",
        "POST",
        &format!("/discord-import/gone/{channel}"),
        root,
        json!({ "question": shown["gone"][0]["question"], "delete": false }),
    )
    .await;
}

async fn agree(fake: &Fake, code: &str) {
    for _ in 0..100 {
        if let Some(answer) = fake.command(fake.owner(), "start", Some(code)).await {
            let button = &answer["data"]["components"][0]["components"][0]["custom_id"];
            fake.press(fake.owner(), button.as_str().unwrap()).await;
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the bot never answered");
}

async fn until(c: &mut Contract, root: &str, state: &str) -> Value {
    for _ in 0..1200 {
        let shown = c.get("getDiscordImport", "/discord-import", root).await;
        if shown["import"]["state"] == state {
            return shown;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the copy never was {state}");
}

/// Somebody asks for a copied account, twice: an administrator says no, then yes.
async fn ask_to_be_somebody(c: &mut Contract, root: &str) {
    let store = &c.state.store;
    let member = store.create_user("asker", "Asker").await.unwrap().id;
    let token = store.open_session(member, "cli").await.unwrap();
    let token = token.access_token;
    let people =
        "SELECT user_id FROM imported_people WHERE is_bot = 0 AND is_webhook = 0 AND is_banned = 0
                   ORDER BY user_id DESC LIMIT 1";
    let person: uuid::Uuid = sqlx::query_scalar(people).fetch_one(&c.pool).await.unwrap();
    let mine = "/me/claim-request";
    for accept in [false, true] {
        let body = json!({ "person_id": person });
        c.json("askToClaim", "POST", mine, &token, body).await;
        c.get("getMyClaimRequest", mine, &token).await;
        let waiting = c.get("listClaimRequests", "/claim-requests", root).await;
        let first = &waiting["people"][0]["requests"][0];
        let more = format!(
            "/claim-requests/people/{person}?after={}",
            uuid::Uuid::nil()
        );
        c.get("listMembersAskingFor", &more, root).await;
        let path = format!("/claim-requests/{}/answer", text(first, "id"));
        let body = json!({ "accept": accept });
        c.json("answerClaimRequest", "POST", &path, root, body)
            .await;
        c.bare("closeMyClaimRequest", "DELETE", mine, &token).await;
    }
}

/// Somebody signs up and is the busiest person of the copy, by a code from the administrator.
async fn claim_somebody(c: &mut Contract, root: &str) {
    let person: uuid::Uuid = sqlx::query_scalar(
        "SELECT user_id FROM imported_people WHERE is_bot = 0 AND is_webhook = 0 AND is_banned = 0
          ORDER BY user_id DESC LIMIT 1",
    )
    .fetch_one(&c.pool)
    .await
    .unwrap();
    let issued = c
        .json(
            "issueDiscordClaimCode",
            "POST",
            &format!("/discord-import/people/{person}/claim-code"),
            root,
            json!({ "password": super::PASSWORD }),
        )
        .await;
    let store = &c.state.store;
    let member = store.create_user("claimer", "Claimer").await.unwrap().id;
    let token = store
        .open_session(member, "cli")
        .await
        .unwrap()
        .access_token;
    let code = json!({ "code": text(&issued, "code") });
    for (operation, path) in [
        ("lookUpDiscordClaim", "/me/discord-claim/preview"),
        ("claimDiscordPerson", "/me/discord-claim"),
    ] {
        c.json(operation, "POST", path, &token, code.clone()).await;
    }
    find_a_copied_message(c, root).await;
}

async fn find_a_copied_message(c: &mut Contract, root: &str) {
    let id: uuid::Uuid = sqlx::query_scalar(
        "SELECT m.id FROM imported_message_extras e JOIN messages m ON m.id = e.message_id
          WHERE m.deleted_at IS NULL LIMIT 1",
    )
    .fetch_one(&c.pool)
    .await
    .unwrap();
    let key = c.state.store.discord_key().await.unwrap();
    let number = Snowflake::imported_from(id, Kind::Message, &key).expect("copied");
    let path = format!("/copied-messages/{}", number.0);
    c.get("findCopiedMessage", &path, root).await;
}
