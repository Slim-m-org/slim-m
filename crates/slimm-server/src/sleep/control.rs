// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Unix socket a supervisor asks on, one JSON object a line, and the way into sleep.

use std::path::Path;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::sync::watch;

use super::note::{self, Note};
use super::parking::{self, Sleep};
use super::{Doorbell, awake, due, memory, work};
use crate::http::LinkedServices;
use crate::state::AppState;
use crate::store::now_ms;

/// Something due sooner than this is waited for awake: a start for it would come too late.
const TOO_SOON_MS: i64 = 15_000;
/// Something that keeps the server awake and is not over yet is looked at again after this long.
const ASK_NO_SOONER: Duration = Duration::from_secs(1);
/// A question is a few dozen bytes.
const LONGEST_LINE: u64 = 1024;
/// A supervisor may hold the note of thousands of sleeping servers.
const LONGEST_VERSION_ANSWER: usize = 8 * 1024;
/// How long the database may take to close; past it the process ends as it would when killed.
const CLOSE_WITHIN: Duration = Duration::from_secs(10);

#[derive(Deserialize)]
#[serde(tag = "ask", rename_all = "snake_case")]
pub(super) enum Question {
    Status,
    Sleep {
        /// The asker keeps the app sockets it opened and has the next server take them up.
        #[serde(default)]
        park: bool,
        /// How long nobody must have done anything here; without it the server's own time.
        #[serde(default)]
        quiet_ms: Option<u32>,
    },
    /// Every socket the asker held is back or given up, so nothing has to wait for them any more.
    Attached,
}

#[derive(Serialize)]
pub(super) struct Status {
    pub(super) version: &'static str,
    pub(super) connections: usize,
    /// Those of them that `"park":true` would leave to the asker.
    pub(super) parkable: usize,
    /// Since when nobody has been connected, or null while somebody is.
    pub(super) quiet_since: Option<i64>,
    pub(super) awake_because: Vec<&'static str>,
    pub(super) next_due_at: Option<i64>,
}

#[derive(Serialize)]
pub(super) struct Verdict {
    pub(super) sleep: bool,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(super) because: Vec<&'static str>,
    pub(super) next_due_at: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) ask_again_at: Option<i64>,
}

#[derive(Serialize)]
struct Failed {
    error: String,
}

pub(super) struct Control {
    pub(super) state: AppState,
    pub(super) links: LinkedServices,
    pub(super) database_path: String,
    pub(super) socket: ControlSocket,
    pub(super) bell: Doorbell,
    pub(super) is_asleep: watch::Sender<bool>,
}

#[cfg(unix)]
pub(crate) struct ControlSocket(tokio::net::UnixListener);

#[cfg(unix)]
impl ControlSocket {
    /// Binds with mode 0600 from the first moment, in place of what a killed server left there.
    pub(crate) fn bind(path: &Path) -> anyhow::Result<Self> {
        use std::os::fd::AsRawFd;
        use std::os::unix::fs::{FileTypeExt, PermissionsExt};

        match std::fs::symlink_metadata(path) {
            Ok(found) if found.file_type().is_socket() => {
                let is_answered = std::os::unix::net::UnixStream::connect(path).is_ok();
                anyhow::ensure!(!is_answered, "another server answers there");
                std::fs::remove_file(path)?;
            }
            Ok(_) => anyhow::bail!("something else is there"),
            Err(_) => {}
        }
        let socket = socket2::Socket::new(socket2::Domain::UNIX, socket2::Type::STREAM, None)?;
        // SAFETY: changes the mode of a socket this function owns; Linux gives it to the file.
        unsafe { libc::fchmod(socket.as_raw_fd(), 0o600) };
        socket.bind(&socket2::SockAddr::unix(path)?)?;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
        socket.listen(8)?;
        socket.set_nonblocking(true)?;
        Self::of(socket.into())
    }

    /// One that listens already and does not block.
    pub(crate) fn of(listener: std::os::unix::net::UnixListener) -> anyhow::Result<Self> {
        Ok(Self(tokio::net::UnixListener::from_std(listener)?))
    }
}

#[cfg(not(unix))]
pub(crate) struct ControlSocket(std::convert::Infallible);

#[cfg(not(unix))]
impl ControlSocket {
    pub(crate) fn bind(_path: &Path) -> anyhow::Result<Self> {
        anyhow::bail!("SLIMM_CONTROL_SOCKET works on Unix only")
    }
}

/// Answers one supervisor at a time, for as long as the process lives.
pub(super) fn spawn(control: Control) {
    #[cfg(unix)]
    crate::blocking::detached(async move {
        loop {
            match control.socket.0.accept().await {
                Ok((stream, _)) => {
                    if let Err(error) = control.talk(stream).await {
                        tracing::debug!(%error, "the control connection broke");
                    }
                }
                Err(error) => {
                    tracing::warn!(%error, "accepting a control connection failed");
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
            }
            if *control.is_asleep.borrow() {
                return;
            }
        }
    });
    #[cfg(not(unix))]
    match control.socket.0 {}
}

fn line(answer: &impl Serialize) -> std::io::Result<Vec<u8>> {
    let mut line = serde_json::to_vec(answer)?;
    line.push(b'\n');
    Ok(line)
}

#[cfg(unix)]
impl Control {
    async fn talk(&self, stream: tokio::net::UnixStream) -> std::io::Result<()> {
        let (read, mut write) = stream.into_split();
        let mut read = BufReader::new(read);
        loop {
            let mut asked = Vec::new();
            let mut limited = (&mut read).take(LONGEST_LINE);
            if limited.read_until(b'\n', &mut asked).await? == 0 {
                return Ok(());
            }
            let answer = match serde_json::from_slice(&asked) {
                Ok(Question::Status) => self.status().await.map(|status| line(&status)),
                Ok(Question::Attached) => {
                    crate::http::ws::parked::wait_no_longer();
                    self.status().await.map(|status| line(&status))
                }
                Ok(Question::Sleep { park, quiet_ms }) => {
                    let quiet = quiet_ms.map(|ms| Duration::from_millis(ms.into()));
                    let terms = work::Terms {
                        may_park: park,
                        quiet: quiet.unwrap_or(work::QUIET),
                    };
                    let (verdict, _closing) = self.sleep(terms).await;
                    let is_over = verdict.sleep;
                    let told = write.write_all(&line(&verdict)?).await;
                    if is_over {
                        self.is_asleep.send_replace(true);
                        return told;
                    }
                    told?;
                    continue;
                }
                Err(error) => {
                    write
                        .write_all(&line(&Failed {
                            error: error.to_string(),
                        })?)
                        .await?;
                    return Ok(());
                }
            };
            let answer = answer.unwrap_or_else(|error| {
                line(&Failed {
                    error: format!("{error:#}"),
                })
            });
            write.write_all(&answer?).await?;
        }
    }

    async fn status(&self) -> anyhow::Result<Status> {
        let terms = work::Terms {
            may_park: false,
            quiet: work::QUIET,
        };
        let awake_because = awake::reasons(&self.state, terms).await?;
        let counts = work::counts(terms);
        Ok(Status {
            version: env!("CARGO_PKG_VERSION"),
            connections: counts.connections,
            parkable: counts.parkable,
            quiet_since: counts
                .quiet_for
                .map(|quiet| now_ms() - quiet.as_millis() as i64),
            awake_because,
            next_due_at: due::next_due(&self.state).await?,
        })
    }

    /// Falls asleep, or says why not. With `sleep: true` the database is closed and the note is
    /// written, and the caller only has to end the process; until then nothing here is final.
    async fn sleep(&self, terms: work::Terms) -> (Verdict, Option<work::Closing>) {
        let no = |because, next_due_at| (Verdict::no(because, next_due_at, terms), None);
        // Before anything is held back, because this is the answer nearly always.
        let busy = work::counts(terms).because;
        if !busy.is_empty() {
            return no(busy, due::next_due(&self.state).await.ok().flatten());
        }
        let Some(closing) = work::close().await else {
            return no(vec!["sweeps"], None);
        };
        if let Err(refused) = self.look(terms).await {
            return (refused, None);
        }
        // While it still listens, since it may take a while on a slow disk.
        if let Err(error) = self.state.store.empty_wal().await {
            tracing::warn!(%error, "could not empty the write-ahead log before sleeping");
        }
        let version_answer = self.version_answer().await;
        let next_due_at = match self.look(terms).await {
            Ok(next_due_at) => next_due_at,
            Err(refused) => return (refused, None),
        };
        if !self.bell.may_close(terms).await {
            let mut because = work::counts(terms).because;
            if because.is_empty() {
                because.push("connections");
            }
            return no(because, next_due_at);
        }
        self.end(next_due_at, version_answer).await;
        let verdict = Verdict {
            sleep: true,
            because: Vec::new(),
            next_due_at,
            ask_again_at: None,
        };
        (verdict, Some(closing))
    }

    /// `None` when it cannot be made or is too long for the note; the server sleeps all the same.
    async fn version_answer(&self) -> Option<Value> {
        let Ok(answer) = crate::http::version_answer(&self.state, &self.links).await else {
            tracing::warn!("could not make the version answer for the time asleep");
            return None;
        };
        let answer = serde_json::to_value(answer).ok()?;
        (answer.to_string().len() <= LONGEST_VERSION_ANSWER).then_some(answer)
    }

    /// When the next thing is due, or the refusal.
    async fn look(&self, terms: work::Terms) -> Result<Option<i64>, Verdict> {
        let looked = async {
            let because = awake::reasons(&self.state, terms).await?;
            let due = due::next_due(&self.state).await?;
            let idle = due::next_idle(&self.state).filter(|_| terms.may_park);
            anyhow::Ok((because, due.into_iter().chain(idle).min()))
        };
        let (mut because, next_due_at) = match looked.await {
            Ok(found) => found,
            Err(error) => {
                tracing::error!(%error, "could not tell whether the server may sleep");
                return Err(Verdict::no(vec!["error"], None, terms));
            }
        };
        if next_due_at.is_some_and(|at| at <= now_ms() + TOO_SOON_MS) {
            because.push("due");
        }
        if because.is_empty() {
            return Ok(next_due_at);
        }
        Err(Verdict::no(because, next_due_at, terms))
    }

    /// Nobody can reach this process any more. What fails here is told and not turned back.
    async fn end(&self, next_due_at: Option<i64>, version_answer: Option<Value>) {
        let sleep = Sleep::new();
        let left = parking::leave_all(&self.state.hub, sleep).await;
        if let Err(error) = memory::keep(&self.state, &self.database_path) {
            tracing::warn!(
                error = format!("{error:#}"),
                "could not write down what memory held"
            );
        }
        self.state.discord_links.fall_asleep().await;
        let closed = tokio::time::timeout(CLOSE_WITHIN, self.state.store.close()).await;
        if closed.is_err() {
            tracing::warn!("the database did not close in time");
        }
        // Read last. While something may still tell of a stored change nobody knows the number.
        let is_final = left.is_settled && closed.is_ok();
        let published = is_final.then(|| self.state.hub.published());
        let note = Note {
            slept_at: now_ms(),
            next_due_at,
            version_answer,
            sleep: Some(sleep),
            moderation_head: Some(self.state.hub.moderation_head()),
            published,
        };
        if let Err(error) = note::leave(&self.database_path, &note, &left.parked) {
            tracing::error!(%error, "could not leave the note of this sleep");
        } else if !crate::db::second_place::fall_asleep().await {
            tracing::warn!("the second place has not confirmed the note of this sleep");
        }
        tracing::info!(next_due_at, "falling asleep");
    }
}

impl Verdict {
    fn no(because: Vec<&'static str>, next_due_at: Option<i64>, terms: work::Terms) -> Self {
        let quiet_for = work::counts(terms).quiet_for.unwrap_or_default();
        let left = terms.quiet.saturating_sub(quiet_for).max(ASK_NO_SOONER);
        Self {
            sleep: false,
            because,
            next_due_at,
            ask_again_at: Some(now_ms() + left.as_millis() as i64),
        }
    }
}
