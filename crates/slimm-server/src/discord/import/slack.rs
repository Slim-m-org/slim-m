// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy from the export file of a Slack workspace: the file arrives in parts, is read into an
//! index, and from there on the copy is the same as any other. docs/slack-import.md has the rest.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use futures_util::{Stream, StreamExt};
use slimm_discord_reader::Source;
use slimm_slack_reader::{Broken, IndexPlace, Origins, Reading, SlackSource, Summary};
use tokio::io::{AsyncSeekExt, AsyncWriteExt};
use uuid::Uuid;

use super::live::{ENDED, Live};
use super::problem::{DISK_FULL, Problem, SERVER_PROBLEM};
use super::{Imports, Refusal, Status, last_time};
use crate::config::Config;
use crate::ids::UserId;
use crate::state::AppState;
use crate::store::discord_import::{Import, ImportState, Origin};
use crate::store::now_ms;

/// The largest part of a file in one request: a proxy in front may take no more than 100 MB, and
/// a part that breaks off on a slow line is sent again.
pub const PART_MAX: u64 = 16 * 1024 * 1024;
/// Exports are text, which shrinks to a tenth or so when it is packed.
const UNPACKS_TO: u64 = 50;
/// The least that all of an export may unpack to.
const ALWAYS_UNPACKS: u64 = 1 << 30;
/// How much larger the index is than the file; 5.2 times for a million short messages.
const INDEX_OF: u64 = 6;
const WAITS_FOR_FILE: Refusal = Refusal::Conflict("the export file is not here yet");

/// What whoever runs this server set for copies from Slack.
#[derive(Debug, Clone)]
pub struct Settings {
    pub is_on: bool,
    pub most_bytes: u64,
    pub origins: Origins,
}

impl Settings {
    pub(super) fn of(config: &Config) -> Self {
        let origin = config.slack_files_url.as_deref();
        Self {
            is_on: config.slack_import,
            most_bytes: config.slack_import_max_bytes,
            origins: origin
                .map_or_else(Origins::default, |origin| Origins(vec![origin.to_owned()])),
        }
    }
}

/// How far the reading of a file is, in bytes that are unpacked.
#[derive(Clone, Default)]
pub(super) struct Pages {
    done: Arc<AtomicU64>,
    all: Arc<AtomicU64>,
}

/// The file of a copy, for whoever uploads it and decides about it.
#[derive(Debug, Clone)]
pub struct ExportStatus {
    pub file_name: String,
    pub size: u64,
    pub received: u64,
    /// While it is being read: the share that is done, from 0 to 1.
    pub read: Option<f64>,
    pub summary: Option<Summary>,
}

/// Why a part was not taken.
#[derive(Debug)]
pub enum NoPart {
    Refused(Refusal),
    /// It broke off; what arrived is kept.
    Cut,
    TooLarge,
    NoRoom,
}

impl<T: Into<Refusal>> From<T> for NoPart {
    fn from(err: T) -> Self {
        Self::Refused(err.into())
    }
}

fn zip_of(state: &AppState, id: Uuid) -> PathBuf {
    state.media.imports_dir().join(format!("{id}.zip"))
}

fn index_of(state: &AppState, id: Uuid) -> IndexPlace {
    IndexPlace {
        path: state.media.imports_dir().join(format!("{id}.index")),
        layer: crate::db::second_place::layer_of_scratch(),
    }
}

/// How much of a file is here: as long as it is, whatever became of the request that wrote it.
async fn received(state: &AppState, id: Uuid) -> anyhow::Result<u64> {
    match tokio::fs::metadata(zip_of(state, id)).await {
        Ok(file) => Ok(file.len()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(0),
        Err(err) => Err(err.into()),
    }
}

/// Deletes the files of copies that are over.
pub(super) async fn tidy(state: &AppState) {
    if let Err(err) = tidied(state).await {
        tracing::error!(error = %err, "the export of a copy that is over was not deleted; the next look tries again");
    }
}

async fn tidied(state: &AppState) -> anyhow::Result<()> {
    // Listed before it is asked whose are needed, so that a file which comes meanwhile stays.
    let mut files = Vec::new();
    let mut found = tokio::fs::read_dir(state.media.imports_dir()).await?;
    while let Some(file) = found.next_entry().await? {
        files.push(file);
    }
    let needed = state.store.settle_slack_exports().await?;
    let needed = needed.map(|id| id.to_string()).unwrap_or_default();
    for file in files {
        let name = file.file_name();
        let is_needed = !needed.is_empty() && name.to_string_lossy().starts_with(&needed);
        if is_needed {
            continue;
        }
        // The index has side files that go by themselves when it closes.
        match tokio::fs::remove_file(file.path()).await {
            Err(err) if err.kind() != std::io::ErrorKind::NotFound => return Err(err.into()),
            _ => {}
        }
    }
    Ok(())
}

fn problem_of(err: &Broken) -> Problem {
    let code = match err {
        Broken::NoRoom => DISK_FULL,
        Broken::Io(_) | Broken::Index(_) => SERVER_PROBLEM,
        _ => "export_unreadable",
    };
    Problem::new(code, err.to_string())
}

impl Imports {
    pub fn slack(&self) -> &Settings {
        &self.0.slack
    }

    /// Begins a copy that waits for a file of this name and size.
    pub async fn begin_slack(
        &self,
        state: &AppState,
        by: UserId,
        (file_name, size): (&str, u64),
    ) -> Result<Status, NoPart> {
        if size > self.0.slack.most_bytes {
            return Err(NoPart::TooLarge);
        }
        if !has_room_for(state, size.saturating_mul(1 + INDEX_OF)) {
            return Err(NoPart::NoRoom);
        }
        let _turn = self.0.turn.lock().await;
        self.may_begin(state).await?;
        crate::discord::settle_old_numbers(&state.store).await?;
        // A removal may have begun meanwhile, and takes the same lock.
        let live = self.0.live.lock().await;
        self.may_begin(state).await?;
        let turn = self.turn_to_write(state).await?;
        let size = i64::try_from(size).map_err(anyhow::Error::from)?;
        let made = state.store.create_slack_import(turn, by, (file_name, size));
        if made.await?.is_none() {
            return Err(Refusal::Conflict("another copy is not finished").into());
        }
        drop(live);
        self.watch(state);
        super::tell::open_apps(state);
        Ok(self.shown(state).await?)
    }

    /// Takes the next part, which begins where the file ends. The last one begins the reading.
    pub async fn receive<B, E>(
        &self,
        state: &AppState,
        offset: u64,
        part: impl Stream<Item = Result<B, E>>,
    ) -> Result<Status, NoPart>
    where
        B: AsRef<[u8]>,
    {
        let import = self.open_import(state).await?;
        let _receiving = self
            .0
            .receiving
            .try_lock()
            .map_err(|_| Refusal::Conflict("another part is still arriving"))?;
        let export = state.store.slack_export(import.id).await?;
        let export = export.filter(|_| import.state == ImportState::Waiting);
        let export = export.ok_or(Refusal::Conflict("this copy waits for no file"))?;
        let held = received(state, import.id).await?;
        if held != offset {
            return Err(Refusal::Conflict("the part does not begin where the file ends").into());
        }
        let left = (export.size as u64).saturating_sub(held);
        if !has_room_for(state, left) {
            return Err(NoPart::NoRoom);
        }
        let written = append(zip_of(state, import.id), (offset, left.min(PART_MAX)), part).await;
        // Cancelled meanwhile, and the file must not come back.
        if self.open_import(state).await?.id != import.id {
            tidy(state).await;
            return Err(ENDED.into());
        }
        state.store.slack_export_grew(import.id).await?;
        if held + written? == export.size as u64 {
            self.read_export(state, &import).await?;
        }
        Ok(self.shown(state).await?)
    }

    /// Reads the file of a copy unless somebody does already.
    pub(super) async fn read_export(
        &self,
        state: &AppState,
        import: &Import,
    ) -> Result<(), Refusal> {
        let export = state.store.slack_export(import.id).await?.ok_or(ENDED)?;
        if received(state, import.id).await? != export.size as u64 {
            return Err(WAITS_FOR_FILE);
        }
        let mut live = self.0.live.lock().await;
        let is_reading = |live: &Live| live.id == import.id && live.answer.is_some();
        if live.as_ref().is_some_and(is_reading) {
            return Ok(());
        }
        let pages = Pages::default();
        let numbers = state
            .store
            .clone()
            .slack_numbers(state.store.discord_key().await?);
        let floor = state.media.clone();
        let reading = Reading {
            zip: zip_of(state, import.id),
            index: index_of(state, import.id),
            file_name: export.file_name,
            most: (export.size as u64)
                .saturating_mul(UNPACKS_TO)
                .max(ALWAYS_UNPACKS),
            has_room: Arc::new(move || !floor.below_free_floor(0, 0)),
            done: pages.done.clone(),
            all: pages.all.clone(),
        };
        let mut new = Live::new(import.id, None, self.0.code.clone());
        new.pages = Some(pages);
        let (imports, state, id) = (self.clone(), state.clone(), import.id);
        new.answer = Some(crate::sleep::work::spawn("discord_import", async move {
            let ended = match slimm_slack_reader::read(reading, numbers).await {
                Ok(summary) => imports.was_read(&state, id, &summary).await,
                Err(err) => Err(problem_of(&err)),
            };
            let Err(why) = ended else { return };
            tracing::warn!(?why, "the export of a Slack workspace could not be read");
            // On its own, because ending the copy stops this task.
            crate::blocking::detached(async move {
                let end = (ImportState::Failed, Some(why));
                if let Err(err) = imports.finish(&state, id, end).await {
                    tracing::error!(?err, "a copy whose file cannot be read could not be ended");
                }
            });
        }));
        *live = Some(new);
        Ok(())
    }

    async fn was_read(&self, state: &AppState, id: Uuid, summary: &Summary) -> Result<(), Problem> {
        let noted = async {
            let store = &state.store;
            let source = SlackSource::open(&index_of(state, id), &self.0.slack.origins).await?;
            let source = source.ok_or_else(|| anyhow::anyhow!("the index is not whole"))?;
            let summary_text = summary.to_json().to_string();
            store.keep_slack_summary(id, &summary_text).await?;
            let guild = (source.guild_id() as i64, source.name());
            let is_named = !summary.workspace.is_empty();
            last_time::choose_again(store, id, guild.0, is_named).await?;
            let now = now_ms();
            store.agree_discord_import(id, guild, None, now).await?;
            super::tell::open_apps(state);
            tokio::fs::remove_file(zip_of(state, id)).await?;
            anyhow::Ok(())
        };
        noted.await.map_err(|err| {
            tracing::error!(error = %err, "an export that was read could not be written down");
            Problem::new(
                SERVER_PROBLEM,
                "this server had a problem; its log says more",
            )
        })
    }

    /// Opens the index of a copy whose file was read.
    pub(super) async fn wake_slack(
        &self,
        state: &AppState,
        import: &Import,
    ) -> Result<(), Refusal> {
        if import.state == ImportState::Waiting {
            return self.read_export(state, import).await;
        }
        {
            let live = self.0.live.lock().await;
            let live = live.as_ref().filter(|live| live.id == import.id);
            if live.is_some_and(|live| live.source.is_some()) {
                return Ok(());
            }
        }
        let index = index_of(state, import.id);
        let source = match SlackSource::open(&index, &self.0.slack.origins).await {
            Ok(Some(source)) => source,
            _ if !index.path.exists() => {
                let words = "the export is not on this server any more; choose the file again, what was copied stays";
                let why = Problem::new("export_gone", words);
                let end = (ImportState::Failed, Some(why));
                self.finish(state, import.id, end).await?;
                return Err(ENDED);
            }
            Ok(None) => return Err(anyhow::anyhow!("the index of an export is not whole").into()),
            Err(err) => return Err(err.into()),
        };
        let mut new = Live::new(import.id, None, self.0.code.clone());
        new.source = Some(Arc::new(source));
        self.keep(state, new).await
    }

    pub(super) async fn export_status(
        &self,
        state: &AppState,
        import: &Import,
    ) -> anyhow::Result<Option<ExportStatus>> {
        if import.origin != Origin::Slack {
            return Ok(None);
        }
        let Some(export) = state.store.slack_export(import.id).await? else {
            return Ok(None);
        };
        let size = export.size as u64;
        let is_waiting = import.state == ImportState::Waiting;
        let received = match is_waiting {
            true => received(state, import.id).await?,
            false => size,
        };
        let live = self.0.live.lock().await;
        let live = live.as_ref().filter(|live| live.id == import.id);
        let pages = live.and_then(|live| live.pages.clone()).unwrap_or_default();
        let all = pages.all.load(Ordering::Relaxed).max(1);
        let done = pages.done.load(Ordering::Relaxed).min(all);
        let summary = export.summary.as_deref().map(serde_json::from_str);
        Ok(Some(ExportStatus {
            file_name: export.file_name,
            size,
            received,
            read: (is_waiting && received == size).then(|| done as f64 / all as f64),
            summary: summary.transpose()?.map(|text| Summary::from_json(&text)),
        }))
    }
}

/// Whether the disk takes so many bytes and keeps what whoever runs this server wants free.
fn has_room_for(state: &AppState, bytes: u64) -> bool {
    !state.media.below_free_floor(bytes, 0)
}

/// Writes a part where it belongs, and says how much of it there was.
async fn append<B: AsRef<[u8]>, E>(
    path: PathBuf,
    (offset, most): (u64, u64),
    part: impl Stream<Item = Result<B, E>>,
) -> Result<u64, NoPart> {
    let mut file = tokio::fs::OpenOptions::new();
    let mut file = file
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)
        .await
        .map_err(anyhow::Error::from)?;
    let to = std::io::SeekFrom::Start(offset);
    file.seek(to).await.map_err(anyhow::Error::from)?;
    let mut part = std::pin::pin!(part);
    let mut written = 0;
    let mut result = Ok(());
    while let Some(bytes) = part.next().await {
        let Ok(bytes) = bytes else {
            result = Err(NoPart::Cut);
            break;
        };
        let bytes = bytes.as_ref();
        if written + bytes.len() as u64 > most {
            result = Err(NoPart::TooLarge);
            break;
        }
        if let Err(err) = file.write_all(bytes).await {
            result = Err(match err.kind() {
                std::io::ErrorKind::StorageFull => NoPart::NoRoom,
                _ => anyhow::Error::from(err).into(),
            });
            break;
        }
        written += bytes.len() as u64;
    }
    file.flush().await.map_err(anyhow::Error::from)?;
    file.sync_data().await.map_err(anyhow::Error::from)?;
    result.map(|()| written)
}
