// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space that gets another owner while the one before is still being answered: what they asked
//! for is refused in the turn that would have written it, however long Discord took before. So is
//! what somebody asked for whose session ended meanwhile.

use std::fmt::Debug;
use std::time::Duration;

use slimm_fake_discord::Spec;
use slimm_fake_discord::rest::TOKEN;
use slimm_server::discord::import::{Options, Refusal};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::store::{PutOut, SessionContext};

use super::world::{SPACE, Side};

struct Owned {
    side: Side,
    next: UserId,
}

impl Owned {
    async fn open() -> Self {
        let spec = Spec {
            messages: 300,
            ..Spec::default()
        };
        let side = Side::new("import-judged", spec).await;
        let next = side.state.store.create_user("mia", "Mia").await.unwrap().id;
        let one = Self { side, next };
        one.give_to(one.side.admin).await;
        one
    }

    async fn give_to(&self, owner: UserId) {
        let sql = "UPDATE space_settings SET owner_id = ?";
        let given = sqlx::query(sql).bind(owner).execute(&self.side.pool);
        given.await.unwrap();
    }

    /// The owner, signed in.
    async fn session(&self) -> SessionContext {
        let store = &self.side.state.store;
        let opened = store.open_session(self.side.admin, "desk").await.unwrap();
        let session = store.authenticate(&opened.access_token).await.unwrap();
        session.unwrap()
    }

    /// Holds the write while `asked` runs, and gives the Space away in it.
    async fn refused<T: Debug>(&self, what: &str, asked: impl Future<Output = Result<T, Refusal>>) {
        let mut held = self.side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
        let give_away = async {
            tokio::time::sleep(Duration::from_millis(400)).await;
            sqlx::query("UPDATE space_settings SET owner_id = ?")
                .bind(self.next)
                .execute(&mut *held)
                .await
                .unwrap();
            held.commit().await.unwrap();
        };
        let (said, ()) = tokio::join!(asked, give_away);
        assert!(matches!(said, Err(Refusal::NotOwner)), "{what}: {said:?}");
        self.give_to(self.side.admin).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_gave_the_space_away_changes_nothing_of_a_copy() {
    let one = Owned::open().await;
    let (side, state) = (&one.side, &one.side.state);
    let admin = side.admin;
    let asked = side.imports().asked_by_owner(one.session().await);

    one.refused("begin", asked.begin(state, admin, TOKEN, (SPACE, None)))
        .await;
    assert_eq!(side.count("SELECT COUNT(*) FROM discord_imports").await, 0);

    side.begin().await;
    let (code, _) = side.status().await.code.unwrap();
    one.refused("another code", asked.renew_code(state)).await;
    assert_eq!(side.status().await.code.unwrap().0, code);
    side.agree().await;

    let options = Options {
        files: false,
        ..Options::default()
    };
    one.refused("the first start", asked.start(state, Some(options)))
        .await;
    let status = side.status().await;
    assert_eq!((status.state, status.options.files), ("ready", true));

    let forget = "UPDATE discord_imports SET token = NULL";
    sqlx::query(forget).execute(&side.pool).await.unwrap();
    side.imports().halt().await;
    one.refused("a token", asked.give_token(state, TOKEN)).await;
    let tokens = "SELECT COUNT(*) FROM discord_imports WHERE token IS NOT NULL";
    assert_eq!(side.count(tokens).await, 0);
    side.imports().give_token(state, TOKEN).await.unwrap();

    side.fake.faults().change(|plan| plan.latency_ms = 50);
    side.start(Options::default()).await;
    one.refused("a pause", asked.pause(state)).await;
    assert_eq!(side.status().await.state, "running");
    side.imports().pause(state).await.unwrap();
    one.refused("going on", asked.start(state, None)).await;
    one.refused("cancelling", asked.cancel(state)).await;
    assert_eq!(side.status().await.state, "paused");
}

#[tokio::test(flavor = "multi_thread")]
async fn whoever_gave_the_space_away_decides_nothing_about_what_was_copied() {
    let one = Owned::open().await;
    let (side, state) = (&one.side, &one.side.state);
    side.copy(Options::default()).await;
    let asked = side.imports().asked_by_owner(one.session().await);

    one.refused("the names", asked.show_names(state, false))
        .await;
    assert!(side.imports().names_shown(state).await.unwrap());

    sqlx::query(
        "INSERT INTO discord_gone (channel, guild_id, is_deleted, messages, up_to)
         SELECT snowflake, guild_id, 1, 1, 7 FROM discord_channels WHERE channel_id IS NOT NULL LIMIT 1",
    )
    .execute(&side.pool)
    .await
    .unwrap();
    let channel: ChannelId = sqlx::query_scalar(
        "SELECT c.channel_id FROM discord_channels c JOIN discord_gone g ON g.channel = c.snowflake",
    )
    .fetch_one(&side.pool)
    .await
    .unwrap();
    one.refused("an answer", asked.answer_gone(state, (channel, 7), true))
        .await;
    let open = "SELECT COUNT(*) FROM discord_gone WHERE state = 'open'";
    assert_eq!(side.count(open).await, 1);

    let (_, name) = side.status().await.guild.unwrap();
    one.refused("the removal", asked.remove(state, side.admin, &name))
        .await;
    assert!(side.imports().removal(state).await.unwrap().is_none());
}

/// Both read that the copy is ready. Whoever writes second must not leave other options under it.
#[tokio::test(flavor = "multi_thread")]
async fn a_start_that_comes_second_leaves_the_options_of_the_first() {
    let one = Owned::open().await;
    let (side, state) = (&one.side, &one.side.state);
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 50);
    let late = Options {
        files: false,
        ..Options::default()
    };
    let mut held = side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let first_runs = async {
        tokio::time::sleep(Duration::from_millis(400)).await;
        sqlx::query("UPDATE discord_imports SET state = 'running'")
            .execute(&mut *held)
            .await
            .unwrap();
        held.commit().await.unwrap();
    };
    let (said, ()) = tokio::join!(side.imports().start(state, Some(late)), first_runs);
    assert!(matches!(said, Err(Refusal::Conflict(_))), "{said:?}");
    assert!(side.status().await.options.files);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_owner_who_was_signed_out_meanwhile_changes_nothing() {
    let one = Owned::open().await;
    let (side, state) = (&one.side, &one.side.state);
    let session = one.session().await;
    let asked = side.imports().asked_by_owner(session.clone());
    let mut held = side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let sign_out = async {
        tokio::time::sleep(Duration::from_millis(400)).await;
        sqlx::query("UPDATE sessions SET revoked_at = 1 WHERE id = ?")
            .bind(session.session_id)
            .execute(&mut *held)
            .await
            .unwrap();
        held.commit().await.unwrap();
    };
    let (said, ()) = tokio::join!(asked.show_names(state, false), sign_out);
    let is_signed_out = matches!(&said, Err(Refusal::Internal(err)) if err.is::<PutOut>());
    assert!(is_signed_out, "{said:?}");
    assert!(side.imports().names_shown(state).await.unwrap());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_start_of_a_copy_cancelled_just_before_does_not_say_that_it_runs() {
    let one = Owned::open().await;
    let (side, state) = (&one.side, &one.side.state);
    side.begin_agreed().await;
    let mut held = side.pool.begin_with("BEGIN IMMEDIATE").await.unwrap();
    let cancelled = async {
        tokio::time::sleep(Duration::from_millis(400)).await;
        sqlx::query("UPDATE discord_imports SET state = 'cancelled'")
            .execute(&mut *held)
            .await
            .unwrap();
        held.commit().await.unwrap();
    };
    let (said, ()) = tokio::join!(side.imports().start(state, None), cancelled);
    let Err(Refusal::Conflict(why)) = said else {
        panic!("{said:?}");
    };
    assert_eq!(why, "there is no copy going on");
}
