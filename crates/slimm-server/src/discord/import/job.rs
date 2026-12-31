// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every part of a running copy shares.

use std::collections::HashSet;
use std::sync::{Arc, RwLock};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use slimm_discord::ids::Snowflake;
use slimm_discord_reader::{End, ReadError, Source};
use tokio::sync::{Mutex, Notify};
use uuid::Uuid;

use super::activity::Activity;
use super::book::Book;
use super::files::LONGEST_REST;
use super::patience::{Patience, WaitingFor};
use super::problem::Problem;
use super::rights::Rights;
use crate::ids::RoleId;
use crate::state::AppState;
use crate::store::discord_import::{Note, Origin};

/// How the copy looks for messages it missed.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Check {
    /// Compare counts and read again where they differ. What an earlier copy finished is read
    /// again whole: no count tells of an edit, and one more and one less look like nothing.
    #[default]
    Counts,
    /// The same without that: only the newest messages of what is finished are read again.
    Quick,
    /// Read every channel a second time and compare every message.
    Full,
    Off,
}

/// What the admin chose.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Options {
    /// Discord's ids of the channels to copy; everything when absent. Threads go with their channel.
    pub channels: Option<Vec<Snowflake>>,
    /// Take over the server's name and picture.
    pub identity: bool,
    pub private_threads: bool,
    pub files: bool,
    /// Fetches the newest files first, and leaves out what this server has no room for.
    pub files_that_fit: bool,
    /// Pictures that get smaller are stored so, and what was sent is not kept.
    pub optimize_files: bool,
    pub avatars: bool,
    /// Give everyone the rights they have on Discord although this Space is in use.
    pub everyone_rights: bool,
    pub check: Check,
    /// With the bot of whoever hosts this server. Never the client's to say.
    pub hosted: bool,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            channels: None,
            identity: true,
            private_threads: true,
            files: true,
            files_that_fit: false,
            optimize_files: false,
            avatars: true,
            everyone_rights: false,
            check: Check::Counts,
            hosted: false,
        }
    }
}

/// Why a copy stopped before its end.
#[derive(Debug)]
pub(in crate::discord) enum Stop {
    /// The owner's agreement is over, so the copy is as well.
    Ended(End),
    /// Discord does not accept the token any more.
    Token,
    /// Something that may work later: the copy waits, paused.
    Later(Problem),
    /// An error of this server, such as a database that was busy for too long.
    Here,
}

impl From<anyhow::Error> for Stop {
    fn from(err: anyhow::Error) -> Self {
        tracing::error!(error = %err, "a Discord import stopped on an error of this server");
        Self::Here
    }
}

impl From<ReadError> for Stop {
    fn from(err: ReadError) -> Self {
        match err {
            ReadError::Ended(end) => Self::Ended(end),
            ReadError::Token => Self::Token,
            other => Self::Later(other.into()),
        }
    }
}

pub(super) struct Job {
    pub state: AppState,
    pub id: Uuid,
    pub origin: Origin,
    pub source: Arc<dyn Source>,
    pub key: [u8; 32],
    pub guild: Snowflake,
    pub everyone: RoleId,
    pub options: Options,
    pub book: RwLock<Book>,
    /// Only one page waits for the database at a time, so people's own messages
    /// never stand in line behind more than one.
    pub writing: Mutex<()>,
    pub new_files: Notify,
    /// Never ends, so what a copy does once at its end is done as things come.
    pub is_sync: bool,
    pub rights: Rights,
    /// Channels that let fewer people in on Discord than here; nothing new goes into them.
    pub closed: RwLock<HashSet<Snowflake>>,
    /// Private threads copied before of which Discord does not say who is in them now.
    pub unlisted: RwLock<HashSet<Snowflake>>,
    pub patience: Arc<Patience>,
    pub activity: Arc<Activity>,
}

const FIRST_WAIT: Duration = Duration::from_secs(2);
const TRIES: u32 = 8;

impl Job {
    pub fn guild_column(&self) -> i64 {
        self.guild.0 as i64
    }

    /// Whose people these are, and what their accounts here are made with.
    pub fn server(&self) -> (Snowflake, &[u8; 32]) {
        (self.guild, &self.key)
    }

    pub fn is_closed(&self, head: Snowflake) -> bool {
        let has = |set: &RwLock<HashSet<Snowflake>>| {
            let set = set.read().expect("nothing panics under this lock");
            set.contains(&head)
        };
        has(&self.closed) || has(&self.unlisted)
    }

    /// Asks again while Discord is out of reach: 2 s, 4 s and so on, eight minutes in all.
    pub async fn patiently<T, F>(&self, mut ask: impl FnMut() -> F) -> Result<T, ReadError>
    where
        F: Future<Output = Result<T, ReadError>>,
    {
        let mut wait = FIRST_WAIT;
        // Held from the first question on, since the reader itself tries for a minute before it gives up.
        let mut waiting = self.patience.wait(WaitingFor::Away);
        for _ in 1..TRIES {
            match ask().await {
                Err(ReadError::Unavailable(why)) => {
                    tracing::warn!(
                        why,
                        wait = wait.as_secs(),
                        "Discord is out of reach, asking again"
                    );
                    waiting = self.patience.wait(WaitingFor::Away);
                    tokio::time::sleep(wait).await;
                    wait *= 2;
                }
                Err(ReadError::Busy(wait)) if wait <= LONGEST_REST => {
                    waiting = self.patience.wait(WaitingFor::Busy);
                    tokio::time::sleep(wait).await;
                }
                answer => {
                    if !matches!(answer, Err(ReadError::Unavailable(_) | ReadError::Busy(_))) {
                        self.patience.heard();
                    }
                    return answer;
                }
            }
        }
        let answer = ask().await;
        drop(waiting);
        answer
    }

    pub async fn note(
        &self,
        kind: &'static str,
        subject: &str,
        detail: &str,
    ) -> anyhow::Result<()> {
        self.state
            .store
            .note_discord_import(self.id, &[note(kind, subject, detail)])
            .await
    }

    pub async fn tally(
        &self,
        kind: &'static str,
        subject: &str,
        detail: &str,
    ) -> anyhow::Result<()> {
        self.state
            .store
            .note_discord_import(self.id, &[tally(kind, subject, detail)])
            .await
    }
}

pub(super) fn note(kind: &'static str, subject: &str, detail: &str) -> Note {
    Note {
        kind,
        subject: subject.to_owned(),
        detail: detail.to_owned(),
        count: 1,
        adds: false,
    }
}

/// One of many of a kind, which the report only counts.
pub(super) fn tally(kind: &'static str, subject: &str, detail: &str) -> Note {
    Note {
        adds: true,
        ..note(kind, subject, detail)
    }
}
