// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A Space that arrives: its pack is taken in, looked at from end to end and brought to this
//! version and this Space's key beside what is here. Only then it takes the place of what is here,
//! from where the only way is on: a stop in the middle is finished by the next start.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use anyhow::{Context, ensure};
use serde::{Deserialize, Serialize};

use super::intake::{self, Intake};
use super::{Asked, DATABASE, MEDIA, MEDIA_FOLDERS, Way};
use crate::blob_seal_sweep::{PassOutcome, SweepSettings, SweepState, run_blob_seal_pass};
use crate::config::Config;
use crate::data_key::parse_key;
use crate::state::AppState;

/// The database as it will be. Whatever is in the folder beside it is no longer needed for that.
const READY: &str = "ready.db";
const REPORT: &str = "ready.json";
const DONE: &str = "done.json";
/// What of the check is behind it. From the next step on the files are no longer as they arrived,
/// so after a stop it goes on from there.
const SUMMED: &str = "summed";
const ADMITTED: &str = "admitted";
const TRY_AGAIN: Duration = Duration::from_secs(5);

#[derive(Debug, Clone, Default, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub(super) enum State {
    #[default]
    Empty,
    Receiving {
        pack: String,
        at: u64,
        bytes: u64,
    },
    Checking,
    /// Nothing here was changed.
    Refused {
        error: String,
    },
    Taking,
    Done(Report),
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub(super) struct Report {
    /// Of the server that ran it before.
    version: String,
    people: i64,
    messages: i64,
    files: i64,
    /// What neither key opened and is as lost as it was before.
    unreadable: usize,
}

#[derive(Debug, Deserialize)]
pub(super) struct Announced {
    pack: String,
    bytes: u64,
    version: String,
    #[serde(default)]
    database_bytes: u64,
}

#[derive(Debug, Deserialize)]
pub(super) struct Finish {
    /// As the old server exported it. A Space that never sealed anything has none.
    #[serde(default)]
    key: Option<String>,
    /// More than its owner may be in this Space already, because it is the one that left.
    #[serde(default)]
    may_replace: bool,
}

struct Inner {
    folder: PathBuf,
    config: Config,
    state: AppState,
    now: Mutex<State>,
    intake: Arc<tokio::sync::Mutex<Option<Intake>>>,
}

#[derive(Clone)]
pub(super) struct Desk(Arc<Inner>);

/// A refusal in words for whoever moves.
pub(super) enum No {
    Because(String),
    /// Another part is wanted, from here.
    NotThere(u64),
}

impl<E: Into<anyhow::Error>> From<E> for No {
    fn from(error: E) -> Self {
        Self::Because(format!("{:#}", error.into()))
    }
}

/// `1.20.3` as numbers. What cannot be read counts as newer than everything.
fn numbers(version: &str) -> (u64, u64, u64) {
    let core = version.trim_start_matches('v').split(['-', '+']).next();
    let mut parts = core.unwrap_or_default().split('.').map(str::parse);
    match (parts.next(), parts.next(), parts.next()) {
        (Some(Ok(one)), Some(Ok(two)), Some(Ok(three))) => (one, two, three),
        _ => (u64::MAX, 0, 0),
    }
}

impl Desk {
    pub(super) fn open(state: &AppState, config: &Config, asked: &Asked) -> anyhow::Result<Self> {
        let folder = super::folder(config, Way::In).join(asked.id());
        std::fs::create_dir_all(&folder)?;
        let this = Self::at(folder, state, config);
        if let Some(ready) = report(&this.0.folder, REPORT)
            && matches!(this.state(), State::Taking)
        {
            tracing::warn!("a move was cut off while the Space took its place; going on");
            let desk = this.clone();
            crate::sleep::work::spawn("move", async move { desk.take(ready).await });
        }
        Ok(this)
    }

    fn at(folder: PathBuf, state: &AppState, config: &Config) -> Self {
        let intake = Intake::read(&folder);
        let (done, ready) = (report(&folder, DONE), report(&folder, REPORT));
        let now = match (&done, &ready, &intake) {
            (Some(done), _, _) => State::Done(done.clone()),
            (_, Some(_), _) => State::Taking,
            (_, _, Some(intake)) => receiving(intake),
            _ => State::Empty,
        };
        Self(Arc::new(Inner {
            folder,
            config: config.clone(),
            state: state.clone(),
            now: Mutex::new(now),
            intake: Arc::new(tokio::sync::Mutex::new(intake)),
        }))
    }

    pub(super) fn state(&self) -> State {
        let now = self.0.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.clone()
    }

    fn set(&self, state: State) {
        *self.0.now.lock().unwrap_or_else(PoisonError::into_inner) = state;
    }

    /// Begins with a pack, or goes on with it. Another one takes the place of what came of the last.
    pub(super) async fn begin(&self, said: Announced) -> Result<State, No> {
        let mut intake = self.0.intake.clone().lock_owned().await;
        match self.state() {
            State::Receiving { pack, bytes, .. } if pack == said.pack && bytes == said.bytes => {
                return Ok(self.state());
            }
            State::Checking | State::Taking | State::Done(_) => return Ok(self.state()),
            _ => {}
        }
        let ours = env!("CARGO_PKG_VERSION");
        if numbers(&said.version) > numbers(ours) {
            return Err(No::Because(format!(
                "that Space runs version {}, which is newer than {ours} here. Nothing was sent",
                said.version
            )));
        }
        let needed = said
            .bytes
            .saturating_add(said.database_bytes.saturating_mul(3));
        if let Some((free, _)) = crate::capacity::host::disk_bytes(&self.0.folder) {
            let mib = |bytes: u64| bytes.div_ceil(1024 * 1024);
            if needed > free {
                return Err(No::Because(format!(
                    "that Space needs {} MiB here while it moves in, and there are {}. Nothing was sent",
                    mib(needed),
                    mib(free)
                )));
            }
        }
        let this = self.clone();
        let begun = tokio::task::spawn_blocking(move || {
            let begun = Intake::begin(&this.0.folder, said.pack, said.bytes)?;
            this.set(receiving(&begun));
            *intake = Some(begun);
            Ok(this.state())
        });
        begun.await?
    }

    /// Takes the bytes from `at` on, and says how far it is. Whoever sends may be gone before they
    /// are on the disk, so the turn is held by the work and not by the request.
    pub(super) async fn put(&self, at: u64, bytes: Vec<u8>) -> Result<u64, No> {
        let mut turn = self.0.intake.clone().lock_owned().await;
        let this = self.clone();
        tokio::task::spawn_blocking(move || match (this.state(), turn.as_mut()) {
            (State::Receiving { .. }, Some(intake)) => this.take_piece(intake, at, &bytes),
            _ => Err(No::Because("no pack is expected now".into())),
        })
        .await?
    }

    fn take_piece(&self, intake: &mut Intake, at: u64, bytes: &[u8]) -> Result<u64, No> {
        if intake.at != at {
            return Err(No::NotThere(intake.at));
        }
        let taken = intake.take(&self.0.folder, bytes);
        let full = |error: &anyhow::Error| {
            let error = error.downcast_ref::<std::io::Error>();
            error.is_some_and(|error| error.kind() == std::io::ErrorKind::StorageFull)
        };
        match &taken {
            Ok(()) => self.set(receiving(intake)),
            // Whoever sends tries a disk again later, but a bad pack stays bad.
            Err(error) if error.is::<std::io::Error>() && !full(error) => {}
            Err(error) => self.set(State::Refused {
                error: format!("{error:#}"),
            }),
        }
        taken?;
        Ok(intake.at)
    }

    /// Looks at the whole pack and lets it take its place. `Taking` can no longer be turned back.
    pub(super) async fn finish(&self, asked: Finish) -> Result<State, No> {
        let turn = self.0.intake.lock().await;
        match (self.state(), &*turn) {
            (State::Receiving { .. }, Some(intake)) if intake.is_whole() => {}
            (State::Receiving { at, .. }, _) => return Err(No::NotThere(at)),
            (now, _) => return Ok(now),
        }
        self.set(State::Checking);
        let this = self.clone();
        crate::sleep::work::spawn("move", async move {
            match this.check(asked).await {
                Ok(report) => {
                    this.set(State::Taking);
                    this.take(report).await;
                }
                Err(error) => {
                    let error = format!("{error:#}");
                    tracing::warn!(error, "the Space that arrived was refused");
                    this.set(State::Refused { error });
                }
            }
        });
        Ok(State::Checking)
    }

    /// Forgets what came, for as long as nothing here was replaced.
    pub(super) async fn forget(&self) -> Result<State, No> {
        let mut intake = self.0.intake.lock().await;
        if matches!(
            self.state(),
            State::Checking | State::Taking | State::Done(_)
        ) {
            return Err(No::Because("it is too late to turn back".into()));
        }
        *intake = None;
        let folder = self.0.folder.clone();
        tokio::task::spawn_blocking(move || {
            std::fs::remove_dir_all(&folder)?;
            std::fs::create_dir_all(&folder)
        })
        .await??;
        self.set(State::Empty);
        Ok(State::Empty)
    }

    async fn check(&self, asked: Finish) -> anyhow::Result<Report> {
        let Inner {
            folder,
            config,
            state,
            ..
        } = &*self.0;
        let others: i64 = state.store.people_who_joined().await?;
        ensure!(
            others <= 1 || asked.may_replace,
            "others are in this Space already, and it would be replaced. Move into a new one"
        );
        let at = folder.clone();
        let facts = tokio::task::spawn_blocking(move || {
            let facts = intake::facts(&at)?;
            if !at.join(SUMMED).exists() {
                intake::check_sums(&at)?;
                write(&at, SUMMED, b"")?;
            }
            anyhow::Ok(facts)
        })
        .await??;
        ensure!(
            numbers(&facts.version) <= numbers(env!("CARGO_PKG_VERSION")),
            "the Space was run by a newer version than there is here"
        );
        let old_key = asked
            .key
            .as_deref()
            .map(str::trim)
            .filter(|key| !key.is_empty());
        let old_key = old_key.map(parse_key).transpose().context("the data key")?;
        let own = state.store.data_key();
        let database = folder.join(DATABASE);
        if !folder.join(ADMITTED).exists() {
            crate::db::moving::admit(&database, old_key.as_ref()).await?;
            for (id, path) in crate::db::moving::arrived_modules(&folder.join("data/modules"))? {
                crate::db::moving::admit_module(&path, &id, old_key.as_ref()).await?;
            }
            write(folder, ADMITTED, b"")?;
        }
        let unreadable = match &old_key {
            Some(old) if old.to_base64() != own.to_base64() => {
                let arrived = Config {
                    database_path: path_text(&database)?,
                    attachments_dir: path_text(&folder.join("data/media"))?,
                    modules_dir: Some(path_text(&folder.join("data/modules"))?),
                    ..config.clone()
                };
                let left = crate::db::key_change::change(&arrived, old, own, true).await?;
                left.files + left.unreadable.len()
            }
            Some(_) => 0,
            None => {
                crate::db::moving::refuse_sealed_values(&database).await?;
                0
            }
        };
        let is_encrypted = state.store.database_key().is_some();
        let ready = folder.join(READY);
        crate::db::moving::rehearse(&database, &ready, own, is_encrypted).await?;
        let (people, messages, files) = crate::db::moving::counted(&ready, own).await?;
        ensure!(
            people > 0,
            "nobody is in that Space, so there is nothing to move"
        );
        let report = Report {
            version: facts.version,
            people,
            messages,
            files,
            unreadable,
        };
        note(folder, REPORT, &report)?;
        // Only for the room, and not before the report stands.
        std::fs::remove_file(&database)?;
        Ok(report)
    }

    async fn take(&self, report: Report) {
        while let Err(error) = self.taken().await {
            tracing::error!(
                error = format!("{error:#}"),
                "the Space that arrived could not take its place yet"
            );
            tokio::time::sleep(TRY_AGAIN).await;
        }
        if let Err(error) = self.tidy(&report) {
            tracing::error!(
                error = format!("{error:#}"),
                "could not note the end of the move"
            );
        }
        tracing::info!(
            people = report.people,
            messages = report.messages,
            "the Space has moved in"
        );
        self.set(State::Done(report));
    }

    /// Each step can be done again, and all of them are after a stop.
    async fn taken(&self) -> anyhow::Result<()> {
        let Inner {
            folder,
            config,
            state,
            ..
        } = &*self.0;
        let own = state.store.data_key().clone();
        let is_encrypted = state.store.database_key().is_some();
        let (folder, config) = (folder.clone(), config.clone());
        tokio::task::spawn_blocking(move || {
            take_media(&folder, Path::new(&config.attachments_dir))?;
            let modules = folder.join("data/modules");
            crate::db::moving::take_modules(&config, &modules, &own, is_encrypted)?;
            let key = is_encrypted.then_some(&own);
            crate::db::moving::take_over(&config, &folder.join(READY), key)
        })
        .await??;
        self.seal_files().await?;
        if let Some(files) = state.media.second_files() {
            files
                .send_all()
                .await
                .context("the second copy of the files")?;
        }
        Ok(())
    }

    /// Only what is sealed has a second copy, so files that came plain do not wait for the sweep.
    async fn seal_files(&self) -> anyhow::Result<()> {
        let state = &self.0.state;
        let settings = SweepSettings {
            bytes_per_sec: u64::MAX,
            backup_status_dir: None,
        };
        let mut sweep = SweepState::default();
        loop {
            let passed = run_blob_seal_pass(&state.store, &state.media, &settings, &mut sweep);
            match passed.await? {
                PassOutcome::Sealed { blobs, .. } if blobs > 0 => {}
                _ => return Ok(()),
            }
        }
    }

    fn tidy(&self, report: &Report) -> anyhow::Result<()> {
        let folder = &self.0.folder;
        note(folder, DONE, report)?;
        std::fs::remove_dir_all(folder.join("data"))?;
        std::fs::remove_file(folder.join(REPORT))?;
        crate::db::moving::forget(&folder.join(READY))
    }
}

fn report(folder: &Path, name: &str) -> Option<Report> {
    let text = std::fs::read(folder.join(name)).ok()?;
    serde_json::from_slice(&text).ok()
}

/// The folder of a move that was cut off while it took its place here.
pub(super) fn cut_off(config: &Config) -> Option<PathBuf> {
    let all = std::fs::read_dir(super::folder(config, Way::In)).ok()?;
    let mut folders = all.filter_map(|entry| Some(entry.ok()?.path()));
    folders.find(|it| report(it, REPORT).is_some() && report(it, DONE).is_none())
}

/// Ends what [`cut_off`] found. What is in the database without it is part of one Space and part of another.
pub(super) async fn end_cut_off(state: &AppState, config: &Config) {
    let Some(folder) = cut_off(config) else {
        return;
    };
    if let Some(ready) = report(&folder, REPORT) {
        tracing::warn!("a move was cut off and nobody asks for it any more; ending it first");
        Desk::at(folder, state, config).take(ready).await;
    }
}

fn receiving(intake: &Intake) -> State {
    State::Receiving {
        pack: intake.pack.clone(),
        at: intake.at,
        bytes: intake.bytes,
    }
}

fn path_text(path: &Path) -> anyhow::Result<String> {
    Ok(path.to_str().context("the path is not UTF-8")?.to_owned())
}

/// On the disk before anybody goes by it.
fn note(folder: &Path, name: &str, report: &Report) -> anyhow::Result<()> {
    write(folder, name, &serde_json::to_vec(report)?)
}

/// Is on the disk for certain once this is back.
fn write(folder: &Path, name: &str, bytes: &[u8]) -> anyhow::Result<()> {
    use std::io::Write as _;
    let new = folder.join(format!("{name}.new"));
    let mut file = std::fs::File::create(&new)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    std::fs::rename(new, folder.join(name))?;
    Ok(std::fs::File::open(folder)?.sync_all()?)
}

fn take_media(folder: &Path, media: &Path) -> anyhow::Result<()> {
    for kind in MEDIA_FOLDERS {
        let (from, to) = (folder.join(MEDIA).join(kind), media.join(kind));
        // Once it is moved a second pass finds nothing here.
        if !from.exists() {
            continue;
        }
        match std::fs::remove_dir_all(&to) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error.into()),
            _ => {}
        }
        std::fs::create_dir_all(media)?;
        std::fs::rename(from, to)?;
    }
    std::fs::File::open(media)?.sync_all()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::numbers;

    #[test]
    fn versions_are_compared_as_numbers() {
        assert!(numbers("0.99.0") < numbers("0.130.0"));
        assert!(numbers("v0.130.0-rc.1") <= numbers("0.130.0"));
        assert!(numbers("soon") > numbers("99.0.0"));
    }
}
