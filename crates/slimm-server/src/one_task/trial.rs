// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Runs what a server does all day on the real database, and has SQLite turn every commit into a
//! rollback. So the code under trial is the code itself, and nothing it writes is ever there.

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;

use anyhow::{Context, bail};
use sqlx::SqlitePool;
use sqlx::sqlite::{SqliteConnectOptions, SqlitePoolOptions};

use crate::db::cipher::{self, DatabaseKey};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{NewMessage, OpenError, SendError, Store};

/// What SQLite answers when a hook has refused a commit (`SQLITE_CONSTRAINT_COMMITHOOK`).
const REFUSED: &str = "531";

/// What could be tried: a Space nobody has joined yet has no account to sign in to.
pub(super) struct Tried {
    pub(super) session: bool,
    pub(super) message: bool,
}

/// Nobody else may have the database open: a trial takes the turn to write.
pub(super) async fn run(path: &Path, key: Option<DatabaseKey>) -> anyhow::Result<Tried> {
    let trial = Trial::open(path, key).await?;
    let tried = trial.all().await;
    trial.store.close().await;
    trial.pool.close().await;
    tried
}

struct Trial {
    store: Store,
    pool: SqlitePool,
    refused: Arc<AtomicU32>,
}

impl Trial {
    async fn open(path: &Path, key: Option<DatabaseKey>) -> anyhow::Result<Self> {
        let refused = Arc::new(AtomicU32::new(0));
        let options = SqliteConnectOptions::new()
            .filename(path)
            .busy_timeout(Duration::from_secs(5))
            .foreign_keys(true);
        let count = refused.clone();
        let pool = SqlitePoolOptions::new()
            .max_connections(2)
            .after_connect(move |connection, _| {
                let count = count.clone();
                let key = key.clone();
                Box::pin(async move {
                    if let Some(key) = &key {
                        cipher::unlock(connection, key).await?;
                    }
                    connection.lock_handle().await?.set_commit_hook(move || {
                        count.fetch_add(1, Ordering::Relaxed);
                        false
                    });
                    Ok(())
                })
            })
            .connect_with(options)
            .await
            .context("opening the database for a trial")?;
        Ok(Self {
            store: Store::new(pool.clone()),
            pool,
            refused,
        })
    }

    async fn all(&self) -> anyhow::Result<Tried> {
        // All that `/healthz` asks.
        self.store.ping().await.context("the health check")?;
        let Some(account) = self.account().await? else {
            return Ok(Tried {
                session: false,
                message: false,
            });
        };
        self.session(account).await.context("signing in")?;
        let channel = self.channel().await?;
        if let Some(channel) = channel {
            let sent = self.message(channel, account).await;
            sent.context("writing a message")?;
        }
        Ok(Tried {
            session: true,
            message: channel.is_some(),
        })
    }

    /// Somebody who can sign in, the owner if there is one.
    async fn account(&self) -> anyhow::Result<Option<UserId>> {
        let found = sqlx::query_scalar(
            "SELECT id FROM users
             WHERE deleted_at IS NULL AND password_hash IS NOT NULL AND is_bot = 0
               AND is_webhook = 0 AND id NOT IN (SELECT user_id FROM space_removals)
             ORDER BY id IS (SELECT owner_id FROM space_settings WHERE id = 1) DESC, id LIMIT 1",
        );
        found
            .fetch_optional(&self.pool)
            .await
            .context("looking for an account")
    }

    async fn channel(&self) -> anyhow::Result<Option<ChannelId>> {
        let found = sqlx::query_scalar(
            "SELECT id FROM channels WHERE kind = 'text' AND deleted_at IS NULL
             ORDER BY position, id LIMIT 1",
        );
        found
            .fetch_optional(&self.pool)
            .await
            .context("looking for a channel")
    }

    /// What a sign-in does once the password was right.
    async fn session(&self, account: UserId) -> anyhow::Result<()> {
        self.store.totp_required_at_sign_in(account).await?;
        let before = self.refused();
        let opened = self
            .store
            .open_session_as(account, "check", None, None, None)
            .await;
        match opened {
            Err(OpenError::Internal(error)) => self.only_refused(before, error),
            Err(other) => bail!("{other:?}"),
            Ok(_) => bail!("it was kept"),
        }
    }

    async fn message(&self, channel: ChannelId, author: UserId) -> anyhow::Result<()> {
        let before = self.refused();
        let message = NewMessage::plain(channel, author, MessageId::generate(), "check");
        match self.store.send_message(message).await {
            Err(SendError::Internal(error)) => self.only_refused(before, error),
            Err(other) => bail!("{other:?}"),
            Ok(_) => bail!("it was kept"),
        }
    }

    fn refused(&self) -> u32 {
        self.refused.load(Ordering::Relaxed)
    }

    /// Good when the write came as far as its commit and failed there, and nowhere before.
    fn only_refused(&self, before: u32, error: anyhow::Error) -> anyhow::Result<()> {
        let found = error.chain().find_map(|cause| cause.downcast_ref());
        let code = match found {
            Some(sqlx::Error::Database(error)) => error.code(),
            _ => None,
        };
        if code.as_deref() == Some(REFUSED) && self.refused() > before {
            return Ok(());
        }
        Err(error)
    }
}
