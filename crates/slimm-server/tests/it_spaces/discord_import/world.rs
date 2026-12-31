// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A made-up Discord server beside a Space, and the comparison of the two.

use std::time::Duration;

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_fake_discord::rest::TOKEN;
use slimm_fake_discord::world::Chan;
use slimm_fake_discord::{Fake, Limits, Spec, World, messages, serve};
use slimm_server::discord::import::{Difference, Imports, Options, SourceConfig, Status};
use slimm_server::discord::link::Links;
use slimm_server::http::AppState;
use slimm_server::ids::UserId;
use slimm_server::media::Media;
use slimm_server::permissions::Permissions;
use slimm_server::store::{LinkedAccount, Store};
use sqlx::SqlitePool;
use uuid::Uuid;

use crate::support::{self, TestDbGuard, TestDirGuard};

pub const SPACE: &str = "https://space.example";

pub struct Side {
    pub fake: Fake,
    pub base: String,
    pub config: SourceConfig,
    pub state: AppState,
    pub pool: SqlitePool,
    pub admin: UserId,
    media: std::path::PathBuf,
    _db: TestDbGuard,
    _dir: TestDirGuard,
}

pub async fn discord(spec: Spec) -> (String, Fake) {
    let limits = Limits {
        off: true,
        ..Limits::default()
    };
    serve(World::new(spec), limits, 3600).await.unwrap()
}

pub fn config(base: &str) -> SourceConfig {
    SourceConfig {
        api: format!("{base}/api/v10"),
        cdn: format!("{base}/cdn"),
        media: format!("{base}/media"),
        file_origins: vec![base.to_owned()],
        per_second: 5000,
        posts_a_minute: 100_000,
        arrivals: Some((100_000.0, 100_000.0)),
        only_guild: None,
        carries_all: true,
        first_wait: Duration::from_millis(20),
        slowest_wait: Duration::from_millis(200),
        ..SourceConfig::default()
    }
}

fn imports(base: &SourceConfig) -> Imports {
    Imports::with(base.clone())
}

fn state_of(store: Store, config: &SourceConfig, media: &std::path::Path) -> AppState {
    let ledger = store.blob_ledger();
    let mut state = support::app::state(store);
    state.discord_imports = imports(config);
    state.discord_links = Links::beside(&state.discord_imports);
    let media = Media::new(media, 50 * 1024 * 1024).unwrap();
    state.media = media.with_ledger(ledger);
    state
}

impl Side {
    pub async fn new(prefix: &str, spec: Spec) -> Self {
        Self::beside(prefix, discord(spec).await).await
    }

    pub async fn beside(prefix: &str, (base, fake): (String, Fake)) -> Self {
        let config = config(&base);
        Self::reaching(prefix, (base, fake), config).await
    }

    /// `config` says which Discord it talks to.
    pub async fn reaching(
        prefix: &str,
        (base, fake): (String, Fake),
        config: SourceConfig,
    ) -> Self {
        let (store, pool, db) = support::new_store_with_pool(prefix).await;
        let (media, dir) = TestDirGuard::new(prefix);
        let admin = store.create_user("admin", "Admin").await.unwrap().id;
        let rights = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        store.create_role("everyone", rights, true).await.unwrap();
        let state = state_of(store, &config, &media);
        Self {
            fake,
            base,
            config,
            state,
            pool,
            admin,
            media,
            _db: db,
            _dir: dir,
        }
    }

    /// Makes the admin one: nobody's account can go from a Space that has no administrator.
    pub async fn with_keeper(&self) {
        let rights = Permissions::ADMINISTRATOR;
        let store = &self.state.store;
        let role = store.create_role("keeper", rights, false).await.unwrap();
        sqlx::query("INSERT INTO member_roles (user_id, role_id) VALUES (?, ?)")
            .bind(self.admin)
            .bind(role)
            .execute(&self.pool)
            .await
            .unwrap();
    }

    /// One whole copy, after the owner agreed to it, and what its report says.
    pub async fn copy(&self, options: Options) -> Vec<Difference> {
        self.begin_agreed().await;
        self.start(options).await;
        self.done().await.report.unwrap().differences
    }

    /// The id something of Discord's has here.
    pub async fn id(&self, kind: Kind, number: u64) -> Uuid {
        Snowflake(number).imported_uuid(kind, &self.key().await)
    }

    /// The same Space after its process died: nothing in memory is left.
    pub async fn restarted(&mut self) {
        self.imports().halt().await;
        self.state = state_of(self.state.store.clone(), &self.config, &self.media);
    }

    /// The same for one that is hosted, whose copies go through the gate.
    pub async fn restarted_hosted(&mut self) {
        let imports = self.imports().clone();
        self.restarted().await;
        self.state.discord_imports = imports.as_after_a_restart();
        self.state.discord_links = Links::beside(&self.state.discord_imports);
    }

    pub fn imports(&self) -> &Imports {
        &self.state.discord_imports
    }

    pub async fn begin(&self) -> Status {
        self.imports()
            .begin(&self.state, self.admin, TOKEN, (SPACE, None))
            .await
            .unwrap()
    }

    pub async fn status(&self) -> Status {
        self.imports().status(&self.state).await.unwrap().unwrap()
    }

    /// What the bot answers to `/move start`, once it listens.
    pub async fn command(&self, user: u64, code: &str) -> Value {
        for _ in 0..40 {
            if let Some(answer) = self.fake.command(user, "start", Some(code)).await {
                return answer;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("the bot never answered");
    }

    /// The server's owner types the code and presses the button.
    pub async fn agree(&self) {
        let (code, _) = self.status().await.code.unwrap();
        let owner = self.fake.owner();
        let answer = self.command(owner, &code).await;
        let button = &answer["data"]["components"][0]["components"][0]["custom_id"];
        self.fake
            .press(owner, button.as_str().unwrap())
            .await
            .unwrap();
        self.until(|status| status.state == "ready").await;
    }

    pub async fn begin_agreed(&self) {
        self.begin().await;
        self.agree().await;
    }

    pub async fn start(&self, options: Options) {
        self.imports()
            .start(&self.state, Some(options))
            .await
            .unwrap();
    }

    pub async fn until(&self, what: impl Fn(&Status) -> bool) -> Status {
        let began = std::time::Instant::now();
        loop {
            let status = self.status().await;
            if what(&status) {
                return status;
            }
            assert!(
                began.elapsed() < Duration::from_secs(120),
                "still waiting: {status:#?}"
            );
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    /// Waits for the end and shows why when it was not a good one.
    pub async fn done(&self) -> Status {
        let status = self
            .until(|s| !matches!(s.state, "running" | "ready"))
            .await;
        assert_eq!((status.state, status.problem.as_deref()), ("done", None));
        status
    }

    /// Discord's messages of a channel that belong here, oldest first.
    pub fn expected(&self, chan: &Chan) -> Vec<u64> {
        let world = self.fake.world();
        let mut ids: Vec<u64> = self.fake.visible(chan);
        ids.sort_unstable();
        ids.retain(|id| {
            // A thread's line that only points at its first message is not one of its own.
            let slot = world.slot_below(chan, id + 1);
            !slot.is_some_and(|n| {
                world.id_at(chan, n) == *id && messages::message(world, "", chan, n)["type"] == 21
            })
        });
        ids
    }

    pub async fn key(&self) -> [u8; 32] {
        self.state.store.discord_key().await.unwrap()
    }

    /// What is here, in the order members see it; lines made for a loose thread left out.
    pub async fn held(&self, chan: u64) -> Vec<u64> {
        let key = self.key().await;
        let channel = Snowflake(chan).imported_uuid(Kind::Channel, &key);
        let ids: Vec<Uuid> = sqlx::query_scalar(
            "SELECT id FROM messages WHERE channel_id = ? AND deleted_at IS NULL ORDER BY seq",
        )
        .bind(channel)
        .fetch_all(&self.pool)
        .await
        .unwrap();
        ids.into_iter()
            .filter_map(|id| {
                Snowflake::from_uuid(id).filter(|s| s.is_imported(id, Kind::Message, &key))
            })
            .map(|s| s.0)
            .collect()
    }

    /// Every message of every channel is here once, in order.
    pub async fn assert_same(&self) {
        let world = self.fake.world();
        let mut total = 0;
        for chan in world.channels.iter().filter(|c| !matches!(c.kind, 4 | 14)) {
            let (expected, held) = (self.expected(chan), self.held(chan.id).await);
            total += held.len();
            if expected != held {
                let missing: Vec<_> = expected
                    .iter()
                    .filter(|id| !held.contains(id))
                    .take(5)
                    .collect();
                let extra: Vec<_> = held
                    .iter()
                    .filter(|id| !expected.contains(id))
                    .take(5)
                    .collect();
                let mut fate = Vec::new();
                for id in &missing {
                    fate.push(self.fate(**id).await);
                }
                panic!(
                    "{} (kind {}, {:?}): {} there, {} here; missing {missing:?} {fate:?}, extra {extra:?}",
                    chan.name,
                    chan.kind,
                    chan.form,
                    expected.len(),
                    held.len()
                );
            }
        }
        assert!(total > 0);
    }

    /// Where a message is that is not where it belongs: its channel, number and when it was deleted.
    async fn fate(&self, message: u64) -> Option<(Uuid, i64, Option<i64>)> {
        sqlx::query_as("SELECT channel_id, seq, deleted_at FROM messages WHERE id = ?")
            .bind(self.id(Kind::Message, message).await)
            .fetch_optional(&self.pool)
            .await
            .unwrap()
    }

    pub async fn count(&self, sql: &'static str) -> i64 {
        sqlx::query_scalar(sql).fetch_one(&self.pool).await.unwrap()
    }
}

/// The findings of one kind, by what they are about.
pub fn about<'a>(report: &'a [Difference], kind: &str) -> Vec<&'a str> {
    let found = report.iter().filter(|d| d.kind == kind);
    found.map(|d| d.subject.as_str()).collect()
}

/// A member with a linked Discord account that nothing was copied for yet.
pub async fn linked(side: &Side, name: &str, discord: u64) -> UserId {
    let store = &side.state.store;
    let member = store.create_user(name, name).await.unwrap().id;
    let account = LinkedAccount {
        provider: "discord".to_owned(),
        external_id: discord.to_string(),
        username: name.to_owned(),
        display_name: None,
        workspace: None,
        linked_at: 1,
        avatar_updated_at: None,
        share_activity: false,
    };
    store.save_linked_account(member, &account).await.unwrap();
    member
}
