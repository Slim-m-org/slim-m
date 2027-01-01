// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Only the server's owner can let a Space read it, and only for as long as
//! they own it and want it.

use std::sync::Arc;
use std::time::Duration;

use serde_json::Value;
use slimm_discord_reader::{
    Agreement, Config, Cursor, End, Offer, ReadError, Reader, Source, Token,
};
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::{Fake, Limits, Spec, World, serve};

const CODE: &str = "ABCDE-12345";
const SPACE: &str = "https://space.example";

async fn discord() -> (String, Fake) {
    let limits = Limits {
        off: true,
        ..Limits::default()
    };
    serve(World::new(Spec::default()), limits, 60)
        .await
        .unwrap()
}

async fn reader(base: &str) -> Arc<Reader> {
    let config = Config {
        api: format!("{base}/api/v10"),
        cdn: format!("{base}/cdn"),
        media: format!("{base}/media"),
        file_origins: vec![base.to_owned()],
        per_second: 5000,
        only_guild: None,
        ..Config::default()
    };
    Reader::connect(Token::new(TOKEN), config).await.unwrap()
}

fn offer(code: &str) -> Offer {
    Offer {
        code: code.into(),
        space: SPACE.into(),
        is_settled: true,
        valid_for: Duration::from_secs(60),
    }
}

fn text(answer: &Value) -> &str {
    answer["data"]["content"].as_str().unwrap_or("")
}

fn button(answer: &Value) -> Option<String> {
    let id = &answer["data"]["components"][0]["components"][0]["custom_id"];
    id.as_str().map(str::to_owned)
}

/// Types the command once the bot listens, which takes a moment after it connects.
async fn start(fake: &Fake, user: u64, code: &str) -> Value {
    for _ in 0..20 {
        if let Some(answer) = fake.command(user, "start", Some(code)).await {
            assert_eq!(
                answer["data"]["flags"], 64,
                "only the caller may see it: {answer}"
            );
            return answer;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("the bot never answered");
}

async fn agreed(fake: &Fake, reader: &Arc<Reader>) -> (Agreement, Arc<dyn Source>) {
    let answered = reader.offer(offer(CODE));
    let asked = start(fake, fake.owner(), CODE).await;
    assert!(text(&asked).contains(SPACE), "{asked}");
    fake.press(fake.owner(), &button(&asked).unwrap())
        .await
        .unwrap();
    let agreement = answered.await.unwrap();
    let source = reader.open(&agreement).await.unwrap();
    (agreement, source)
}

async fn read_one(source: &Arc<dyn Source>, fake: &Fake) -> Result<Vec<Value>, ReadError> {
    source
        .page(fake.world().channels[6].id, Cursor::Newest, 1)
        .await
}

fn channel_reads(fake: &Fake) -> u64 {
    fake.asked()
        .iter()
        .filter(|(route, _)| route.starts_with("channels") || route.ends_with("channels"))
        .map(|(_, n)| n)
        .sum()
}

#[tokio::test]
async fn the_owner_agrees_and_only_then_channels_are_read() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let answered = reader.offer(offer(CODE));
    let asked = start(&fake, fake.owner(), "abcde12345").await;
    assert_eq!(channel_reads(&fake), 0);
    fake.press(fake.owner(), &button(&asked).unwrap())
        .await
        .unwrap();
    let agreement = answered.await.unwrap();
    assert_eq!(
        (agreement.guild, agreement.owner),
        (fake.world().guild, fake.owner())
    );
    let source = reader.open(&agreement).await.unwrap();
    assert_eq!(read_one(&source, &fake).await.unwrap().len(), 100);
}

#[tokio::test]
async fn an_administrator_is_refused() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let mut answered = reader.offer(offer(CODE));
    let refused = start(&fake, fake.world().people.id(5), CODE).await;
    assert!(text(&refused).contains("Only the owner"), "{refused}");
    assert!(button(&refused).is_none());
    assert!(answered.try_recv().is_err());
    assert_eq!(channel_reads(&fake), 0);
}

#[tokio::test]
async fn an_administrator_cannot_press_the_owners_button() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let mut answered = reader.offer(offer(CODE));
    let asked = start(&fake, fake.owner(), CODE).await;
    let pressed = fake
        .press(fake.world().people.id(5), &button(&asked).unwrap())
        .await
        .unwrap();
    assert!(text(&pressed).contains("Only the owner"), "{pressed}");
    assert!(answered.try_recv().is_err());
}

#[tokio::test]
async fn a_former_owner_is_refused_even_between_command_and_button() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let mut answered = reader.offer(offer(CODE));
    let former = fake.owner();
    let asked = start(&fake, former, CODE).await;
    fake.give_to(fake.world().people.id(9));
    let pressed = fake.press(former, &button(&asked).unwrap()).await.unwrap();
    assert!(text(&pressed).contains("Only the owner"), "{pressed}");
    assert!(text(&start(&fake, former, CODE).await).contains("Only the owner"));
    assert!(answered.try_recv().is_err());
}

#[tokio::test]
async fn a_wrong_an_expired_and_another_spaces_code_are_refused() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let _waiting = reader.offer(offer(CODE));
    let expired = Offer {
        valid_for: Duration::ZERO,
        ..offer("ZZZZZ-99999")
    };
    let _late = reader.offer(expired);
    // "OTHER" was given out by a Space this reader does not read for.
    for code in ["ABCDE-12346", "ZZZZZ-99999", "OTHER-55555", ""] {
        let refused = start(&fake, fake.owner(), code).await;
        assert!(
            text(&refused).contains("not known here"),
            "{code}: {refused}"
        );
        assert!(button(&refused).is_none());
    }
}

#[tokio::test]
async fn a_code_works_once() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let (_, _source) = agreed(&fake, &reader).await;
    assert!(text(&start(&fake, fake.owner(), CODE).await).contains("not known here"));
}

#[tokio::test]
async fn the_owner_stops_it() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let (agreement, source) = agreed(&fake, &reader).await;
    fake.command(fake.world().people.id(5), "stop", None)
        .await
        .unwrap();
    assert!(
        read_one(&source, &fake).await.is_ok(),
        "an administrator cannot stop it either"
    );
    fake.command(fake.owner(), "stop", None).await.unwrap();
    assert_eq!(source.end().await, End::Stopped);
    assert_eq!(
        read_one(&source, &fake).await,
        Err(ReadError::Ended(End::Stopped))
    );
    assert_eq!(agreement.space, SPACE);
}

/// Between the button and the moment the Space takes the agreement up, and after a restart.
#[tokio::test]
async fn a_stop_before_anybody_follows_the_agreement_is_not_lost() {
    let (base, fake) = discord().await;
    let first = reader(&base).await;
    let answered = first.offer(offer(CODE));
    let asked = start(&fake, fake.owner(), CODE).await;
    let pressed = button(&asked).unwrap();
    fake.press(fake.owner(), &pressed).await.unwrap();
    let agreement = answered.await.unwrap();
    let ended = Some(ReadError::Ended(End::Stopped));
    let said = fake.command(fake.owner(), "stop", None).await.unwrap();
    assert!(text(&said).starts_with("Stopped"), "{said}");
    assert_eq!(first.open(&agreement).await.err(), ended);

    // Agreeing again counts.
    let (agreement, source) = agreed(&fake, &first).await;
    assert!(read_one(&source, &fake).await.is_ok());
    drop((source, first));

    let second = reader(&base).await;
    // The bot listens a moment after it signed in.
    start(&fake, fake.owner(), CODE).await;
    fake.command(fake.owner(), "stop", None).await.unwrap();
    assert_eq!(second.open(&agreement).await.err(), ended);
}

#[tokio::test]
async fn a_new_owner_ends_it_in_the_middle() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let (agreement, source) = agreed(&fake, &reader).await;
    read_one(&source, &fake).await.unwrap();
    fake.give_to(fake.world().people.id(9));
    assert_eq!(source.end().await, End::OwnerChanged);
    let before = channel_reads(&fake);
    assert_eq!(
        read_one(&source, &fake).await,
        Err(ReadError::Ended(End::OwnerChanged))
    );
    assert_eq!(channel_reads(&fake), before);
    let again = reader.open(&agreement).await;
    assert_eq!(again.err(), Some(ReadError::Ended(End::OwnerChanged)));
}

#[tokio::test]
async fn removing_the_bot_ends_it() {
    let (base, fake) = discord().await;
    let reader = reader(&base).await;
    let (_, source) = agreed(&fake, &reader).await;
    fake.remove_bot();
    assert_eq!(source.end().await, End::BotRemoved);
}

#[tokio::test]
async fn after_a_restart_the_owner_is_asked_for_again() {
    let (base, fake) = discord().await;
    let first = reader(&base).await;
    let (agreement, source) = agreed(&fake, &first).await;
    drop((source, first));
    let second = reader(&base).await;
    let source = second.open(&agreement).await.unwrap();
    assert!(read_one(&source, &fake).await.is_ok());
    drop((source, second));
    fake.give_to(fake.world().people.id(9));
    let third = reader(&base).await;
    assert_eq!(
        third.open(&agreement).await.err(),
        Some(ReadError::Ended(End::OwnerChanged))
    );
}

#[tokio::test]
async fn another_server_is_never_looked_at() {
    let (base, fake) = discord().await;
    let config = Config {
        api: format!("{base}/api/v10"),
        only_guild: Some(1),
        per_second: 5000,
        ..Config::default()
    };
    let reader = Reader::connect(Token::new(TOKEN), config).await.unwrap();
    let _waiting = reader.offer(offer(CODE));
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(
        fake.command(fake.owner(), "start", Some(CODE))
            .await
            .is_none()
    );
    assert!(
        fake.asked()
            .keys()
            .all(|route| !route.starts_with("guilds")),
        "{:?}",
        fake.asked()
    );
}
