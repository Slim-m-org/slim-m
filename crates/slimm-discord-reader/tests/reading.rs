// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The walk through a channel holds under limits, errors and cut connections.

use std::sync::Arc;
use std::time::Duration;

use futures_util::TryStreamExt;
use slimm_discord_reader::{Agreement, Config, Cursor, ReadError, Reader, Source, Token};
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::{Fake, Limits, Spec, World, serve};

async fn open(limits: Limits, link_seconds: u64) -> (Fake, Arc<dyn Source>) {
    let (base, fake) = serve(World::new(Spec::default()), limits, link_seconds)
        .await
        .unwrap();
    let config = Config {
        api: format!("{base}/api/v10"),
        cdn: format!("{base}/cdn"),
        media: format!("{base}/media"),
        file_origins: vec![base],
        per_second: 5000,
        only_guild: None,
        ..Config::default()
    };
    let reader = Reader::connect(Token::new(TOKEN), config).await.unwrap();
    let agreement = Agreement {
        guild: fake.world().guild,
        owner: fake.owner(),
        space: "https://space.example".into(),
        agreed_at_ms: 0,
        name: String::new(),
    };
    let source = reader.open(&agreement).await.unwrap();
    (fake, source)
}

fn unlimited() -> Limits {
    Limits {
        off: true,
        ..Limits::default()
    }
}

async fn walk(source: &Arc<dyn Source>, channel: u64) -> Vec<u64> {
    let mut seen = Vec::new();
    let mut cursor = Cursor::Newest;
    loop {
        let page = source.page(channel, cursor, 1).await.unwrap();
        let ids = page
            .iter()
            .map(|m| m["id"].as_str().unwrap().parse::<u64>().unwrap());
        seen.extend(ids);
        match page.last() {
            Some(_) => cursor = Cursor::Before(*seen.last().unwrap()),
            None => break,
        }
    }
    seen.reverse();
    seen
}

#[tokio::test]
async fn errors_and_cut_answers_lose_nothing() {
    let (fake, source) = open(unlimited(), 60).await;
    fake.faults().change(|plan| {
        plan.error_every = 5;
        plan.cut_every = 7;
    });
    let general = &fake.world().channels[6];
    assert_eq!(walk(&source, general.id).await, fake.visible(general));
}

#[tokio::test]
async fn the_limit_is_kept_without_a_refusal() {
    let limits = Limits {
        speed: 20.0,
        ..Limits::default()
    };
    let (fake, source) = open(limits, 60).await;
    let general = &fake.world().channels[6];
    let seen = walk(&source, general.id).await;
    assert_eq!(seen, fake.visible(general));
    let asked = fake.asked()["channels/messages"];
    assert_eq!(
        asked,
        seen.len().div_ceil(100) as u64 + 1,
        "a refused request would count twice"
    );
}

#[tokio::test]
async fn a_forbidden_channel_and_a_dead_token_say_so() {
    let (fake, source) = open(unlimited(), 60).await;
    let general = fake.world().channels[6].id;
    fake.faults().change(|plan| {
        plan.forbidden.insert(general);
    });
    assert_eq!(
        source.page(general, Cursor::Newest, 1).await,
        Err(ReadError::Forbidden)
    );
    fake.faults().change(|plan| plan.token_revoked = true);
    assert_eq!(
        source.page(general, Cursor::Newest, 1).await,
        Err(ReadError::Token)
    );
}

#[tokio::test]
async fn a_file_streams_until_its_address_runs_out() {
    let (fake, source) = open(unlimited(), 2).await;
    let general = fake.world().channels[6].id;
    let mut cursor = Cursor::Newest;
    let file = loop {
        let page = source.page(general, cursor, 1).await.unwrap();
        if let Some(found) = page.iter().find_map(|m| m["attachments"].get(0).cloned()) {
            break found;
        }
        cursor = Cursor::Before(
            page.last().unwrap()["id"]
                .as_str()
                .unwrap()
                .parse()
                .unwrap(),
        );
    };
    let url = file["url"].as_str().unwrap().to_owned();
    let stream = source.file(url.clone()).await.unwrap();
    let bytes: Vec<u8> = stream.bytes.try_concat().await.unwrap();
    assert_eq!(bytes.len() as u64, file["size"].as_u64().unwrap());
    tokio::time::sleep(Duration::from_millis(3100)).await;
    assert_eq!(source.file(url).await.err(), Some(ReadError::NotFound));
    let elsewhere = source.file("http://127.0.0.1:1/x".into()).await;
    assert_eq!(elsewhere.err(), Some(ReadError::Forbidden));
}

#[tokio::test]
async fn an_address_that_ran_out_is_renewed_also_for_a_file_of_another_server() {
    let (fake, source) = open(unlimited(), 60).await;
    let address = |id: u64| format!("https://cdn.discordapp.com/attachments/9/{id}/a.txt?ex=5&");
    let fresh = source.fresh_addresses(vec![address(1), address(2)]).await;
    let fresh = fresh.unwrap();
    assert_eq!(fresh.len(), 2);
    for address in fresh {
        source.file(address).await.unwrap();
    }
    let too_many = (0..51).map(address).collect();
    let refused = source.fresh_addresses(too_many).await.unwrap_err();
    assert!(matches!(refused, ReadError::Refused { status: 400, .. }));
    fake.faults().change(|plan| plan.no_fresh_addresses = true);
    let refused = source.fresh_addresses(vec![address(1)]).await;
    assert_eq!(refused, Err(ReadError::Forbidden));
}
