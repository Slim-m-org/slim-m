// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message that Discord showed and that is not here afterwards is read again, or reported.

use slimm_fake_discord::Spec;
use slimm_server::discord::import::Options;

use super::world::Side;

/// A second copy with three new messages, the middle one of which is lost `times` times.
async fn lost(times: i64) -> (Side, u64, Vec<(String, i64)>) {
    let spec = Spec {
        messages: 2000,
        people: 40,
        ..Spec::default()
    };
    let side = Side::new("import-proof", spec).await;
    side.copy(Options::default()).await;
    let place = side.fake.world().channels[6].id;
    for text in ["first", "second", "third"] {
        side.fake.say(place, 4, text);
    }
    for sql in [
        "CREATE TABLE lost (times INTEGER NOT NULL)",
        "CREATE TRIGGER lose AFTER INSERT ON messages
           WHEN new.content = 'second' AND (SELECT times FROM lost) > 0
         BEGIN
           UPDATE lost SET times = times - 1;
           DELETE FROM messages WHERE id = new.id;
         END",
    ] {
        sqlx::query(sql).execute(&side.pool).await.unwrap();
    }
    sqlx::query("INSERT INTO lost VALUES (?)")
        .bind(times)
        .execute(&side.pool)
        .await
        .unwrap();
    let report = side.copy(Options::default()).await;
    let told = report.into_iter().filter(|one| one.kind == "lost");
    (
        side,
        place,
        told.map(|one| (one.subject, one.count)).collect(),
    )
}

#[tokio::test(flavor = "multi_thread")]
async fn what_got_lost_after_it_was_shown_is_read_again() {
    let (side, _, told) = lost(1).await;
    let left: i64 = sqlx::query_scalar("SELECT times FROM lost")
        .fetch_one(&side.pool)
        .await
        .unwrap();
    assert_eq!(left, 0, "nothing was lost, so this proves nothing");
    side.assert_same().await;
    assert_eq!(told, []);
}

#[tokio::test(flavor = "multi_thread")]
async fn what_stays_lost_is_in_the_report() {
    let (side, place, told) = lost(1000).await;
    let world = side.fake.world();
    let channel = world.channels.iter().find(|c| c.id == place).unwrap();
    assert_eq!(
        side.held(place).await.len() + 1,
        side.expected(channel).len()
    );
    assert_eq!(told, [(channel.name.clone(), 1)]);
}
