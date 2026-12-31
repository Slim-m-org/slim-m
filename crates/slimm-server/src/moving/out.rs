// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Packing a Space that leaves. It is read only by then, so one copy of the databases and a second
//! name for every stored file are the Space as it is, whatever happens to it while it is fetched.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use anyhow::Context;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use super::pack::{self, Entry, Pack, Source};
use super::{Asked, DATABASE, FACTS, FOLDER, FORMAT, MEDIA, MEDIA_FOLDERS, MODULES, SUMS, Way};
use crate::arrange::Arrange as _;
use crate::config::Config;
use crate::state::AppState;

const LIST: &str = "pack.json";

/// What whoever takes the pack in can know before all of it is there.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct Facts {
    pub(super) format: u32,
    /// Of the server that ran it.
    pub(super) version: String,
    pub(super) database_bytes: u64,
    pub(super) files: u64,
    pub(super) files_bytes: u64,
}

/// A file that whoever runs this server wants in the pack too, such as how to start it.
#[derive(Debug, Deserialize)]
pub(super) struct Extra {
    name: String,
    text: String,
}

#[derive(Debug, Clone, Default, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub(super) enum State {
    #[default]
    None,
    Making,
    Ready {
        bytes: u64,
        sha256: String,
        left_out: Vec<String>,
    },
    Failed {
        error: String,
    },
}

struct Inner {
    folder: PathBuf,
    id: String,
    media: PathBuf,
    config: Config,
    state: AppState,
    now: Mutex<(State, Option<Arc<Pack>>)>,
}

#[derive(Clone)]
pub(super) struct Packer(Arc<Inner>);

fn ready(pack: &Pack) -> State {
    State::Ready {
        bytes: pack.bytes,
        sha256: pack.sha256.clone(),
        left_out: pack.left_out.clone(),
    }
}

impl Packer {
    pub(super) fn new(state: &AppState, config: &Config, asked: &Asked) -> Self {
        let folder = super::folder(config, Way::Out);
        let known = std::fs::read(folder.join(LIST)).ok();
        let known = known.and_then(|text| serde_json::from_slice::<Pack>(&text).ok());
        let known = known.filter(|pack| pack.id == asked.id()).map(Arc::new);
        let now = known.as_deref().map(ready).unwrap_or_default();
        Self(Arc::new(Inner {
            folder,
            id: asked.id(),
            media: PathBuf::from(&config.attachments_dir),
            config: config.clone(),
            state: state.clone(),
            now: Mutex::new((now, known)),
        }))
    }

    pub(super) fn folder(&self) -> PathBuf {
        self.0.folder.clone()
    }

    pub(super) fn state(&self) -> State {
        let now = self.0.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.0.clone()
    }

    pub(super) fn pack(&self) -> Option<Arc<Pack>> {
        let now = self.0.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.1.clone()
    }

    /// Begins once, however often it is asked.
    pub(super) fn begin(&self, extras: Vec<Extra>) -> State {
        let mut now = self.0.now.lock().unwrap_or_else(PoisonError::into_inner);
        if matches!(now.0, State::None | State::Failed { .. }) {
            now.0 = State::Making;
            let this = self.clone();
            crate::sleep::work::spawn("move", async move { this.make(extras).await });
        }
        now.0.clone()
    }

    async fn make(&self, extras: Vec<Extra>) {
        let made = self.made(extras).await;
        let mut now = self.0.now.lock().unwrap_or_else(PoisonError::into_inner);
        *now = match made {
            Ok(pack) => {
                tracing::info!(bytes = pack.bytes, "the Space is packed");
                (ready(&pack), Some(Arc::new(pack)))
            }
            Err(error) => {
                tracing::error!(
                    error = format!("{error:#}"),
                    "the Space could not be packed"
                );
                let error = format!("{error:#}");
                (State::Failed { error }, None)
            }
        };
    }

    async fn made(&self, extras: Vec<Extra>) -> anyhow::Result<Pack> {
        let inner = &self.0;
        anyhow::ensure!(
            inner.state.hub.is_read_only(),
            "a Space is packed only while it is read only"
        );
        if let Some(files) = inner.state.media.second_files() {
            files.bring_all().await.context("fetching stored files")?;
        }
        let key = inner.state.store.database_key().cloned();
        let (folder, config) = (inner.folder.clone(), inner.config.clone());
        let (media, id) = (inner.media.clone(), inner.id.clone());
        crate::blocking::blocking(move || {
            match std::fs::remove_dir_all(&folder) {
                Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error)?,
                _ => std::fs::create_dir_all(folder.join("modules"))?,
            }
            let copies = crate::db::moving::copies(&config, key.as_ref(), &folder)?;
            let files = media_files(&media, &folder)?;
            assembled(&folder, id, extras, copies, files)
        })
        .await?
    }
}

/// Gives every stored file a second name in `folder`, so that it stays as it is.
fn media_files(media: &Path, folder: &Path) -> anyhow::Result<Vec<Entry>> {
    let mut entries = Vec::new();
    for kind in MEDIA_FOLDERS {
        std::fs::create_dir_all(folder.join(kind))?;
        let found = match std::fs::read_dir(media.join(kind)) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            found => found?,
        };
        for file in found {
            let file = file?;
            let Some(name) = file.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            if !file.file_type()?.is_file() || !super::tar::is_media_name(&name) {
                continue;
            }
            let own = PathBuf::from(kind).join(&name);
            std::fs::hard_link(file.path(), folder.join(&own))?;
            entries.push(Entry {
                name: format!("{MEDIA}{kind}/{name}"),
                size: std::fs::metadata(folder.join(&own))?.len(),
                source: Source::File(own),
            });
        }
    }
    entries.arrange_by(|one, other| one.name.cmp(&other.name));
    Ok(entries)
}

fn assembled(
    folder: &Path,
    id: String,
    extras: Vec<Extra>,
    copies: crate::db::moving::Copies,
    files: Vec<Entry>,
) -> anyhow::Result<Pack> {
    let entry = |name: String, path: &str| -> anyhow::Result<Entry> {
        let size = std::fs::metadata(folder.join(path))?.len();
        let source = Source::File(path.into());
        Ok(Entry { name, size, source })
    };
    let mut data = vec![entry(DATABASE.to_owned(), "slimm.db")?];
    for id in &copies.modules {
        let own = format!("modules/{id}.db");
        data.push(entry(format!("{MODULES}{id}.db"), &own)?);
    }
    let database_bytes = data.iter().map(|entry| entry.size).sum();
    let facts = Facts {
        format: FORMAT,
        version: env!("CARGO_PKG_VERSION").to_owned(),
        database_bytes,
        files: files.len() as u64,
        files_bytes: files.iter().map(|entry| entry.size).sum(),
    };
    data.extend(files);
    let mut entries = vec![Entry::text(
        FACTS.to_owned(),
        serde_json::to_string_pretty(&facts)? + "\n",
    )];
    for extra in extras {
        entries.push(Entry::text(extra.name, extra.text));
    }
    entries.extend(data);
    let mut sums = String::new();
    for entry in &entries {
        let sum = match &entry.source {
            Source::Text(text) => crate::media::to_hex(&Sha256::digest(text)),
            Source::File(path) => pack::sha256_of(&folder.join(path))?,
        };
        sums.push_str(&format!("{sum}  {}\n", entry.name));
    }
    entries.push(Entry::text(SUMS.to_owned(), sums));
    for entry in &mut entries {
        entry.name.insert_str(0, FOLDER);
    }
    let mtime = u64::try_from(crate::store::now_ms() / 1000)?;
    let mut sum = Sha256::new();
    let give = |bytes: axum::body::Bytes| {
        sum.update(&bytes);
        true
    };
    pack::write(folder, &entries, mtime, (0, u64::MAX), give)?;
    let pack = Pack {
        id,
        mtime,
        bytes: pack::length(&entries),
        sha256: crate::media::to_hex(&sum.finalize()),
        entries,
        left_out: copies.left_out,
    };
    let new = folder.join("pack.json.new");
    std::fs::write(&new, serde_json::to_vec(&pack)?)?;
    std::fs::rename(new, folder.join(LIST))?;
    Ok(pack)
}
