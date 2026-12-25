// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a whole Space to another machine in one file, and taking such a file in.
//!
//! Off unless `SLIMM_MOVE_PACK` is set by whoever runs this server. The file, the messages and the
//! order of the steps are in docs/internals.md, "Moving a Space".

mod arrive;
mod http;
mod intake;
mod out;
mod pack;
mod seal;
mod tar;

use std::path::{Path, PathBuf};

use anyhow::{Context, bail};
use axum::Router;
use sha2::{Digest, Sha256};

use crate::config::Config;
use crate::state::AppState;

/// Of the pack. Another number is another way to read it.
const FORMAT: u32 = 1;
/// The folder everything in the pack lies in.
const FOLDER: &str = "slimm-space/";
const FACTS: &str = "slimm-pack.json";
const SUMS: &str = "SHA256SUMS";
const DATABASE: &str = "data/slimm.db";
const MODULES: &str = "data/modules/";
const MEDIA: &str = "data/media/";
/// The folders of the media root that a pack has. Archives and previews are made again.
const MEDIA_FOLDERS: [&str; 2] = ["attachments", "avatars"];

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Way {
    Out,
    In,
}

/// What `SLIMM_MOVE_PACK` asks for.
#[derive(Clone)]
pub(crate) struct Asked {
    pub(crate) way: Way,
    word_sha256: [u8; 32],
}

impl Asked {
    pub(crate) fn of(config: &Config) -> anyhow::Result<Option<Self>> {
        let Some(text) = &config.move_pack else {
            return Ok(None);
        };
        let (way, sum) = text
            .split_once(':')
            .context("SLIMM_MOVE_PACK has to be out:<sum> or in:<sum>")?;
        let way = match way {
            "out" => Way::Out,
            "in" => Way::In,
            _ => bail!("SLIMM_MOVE_PACK has to begin with out: or in:"),
        };
        let sum = crate::media::from_hex(sum).and_then(|sum| sum.try_into().ok());
        let word_sha256 = sum.context("SLIMM_MOVE_PACK has no SHA-256 after the colon")?;
        Ok(Some(Self { way, word_sha256 }))
    }

    pub(crate) fn is_arriving(&self) -> bool {
        self.way == Way::In
    }

    /// The word is random, so how long the comparison of its sums takes tells nothing of use.
    fn fits(&self, word: &str) -> bool {
        Sha256::digest(word)[..] == self.word_sha256
    }

    /// Names this move, so that what is left of an earlier one is never taken for it.
    fn id(&self) -> String {
        crate::media::to_hex(&self.word_sha256[..8])
    }
}

/// Where a move keeps its files: beside the database, so that a file can be linked or renamed.
fn folder(config: &Config, way: Way) -> PathBuf {
    let database = Path::new(&config.database_path);
    let name = match way {
        Way::Out => "out",
        Way::In => "in",
    };
    database.with_file_name("moving").join(name)
}

/// Deletes what moves of before left, except what `asked` goes on with. Nothing is asked for in nearly every start.
pub(crate) async fn clear(config: &Config, asked: Option<&Asked>) {
    for way in [Way::Out, Way::In] {
        let goes_on = asked.is_some_and(|asked| asked.way == way);
        if goes_on || way == Way::In && is_cut_off(config) {
            continue;
        }
        match tokio::fs::remove_dir_all(folder(config, way)).await {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
                tracing::warn!(%error, "what an earlier move left could not be deleted");
            }
            _ => {}
        }
    }
}

/// Whether a Space was taking its place here when the server stopped. That can only go on.
pub(crate) fn is_cut_off(config: &Config) -> bool {
    arrive::cut_off(config).is_some()
}

/// For a start that no longer asks for that move.
pub(crate) async fn end_cut_off(state: &AppState, config: &Config) {
    arrive::end_cut_off(state, config).await;
}

/// The routes of a move: beside `router` when the Space leaves, instead of it while one arrives.
pub(crate) fn mount(
    router: Router,
    asked: &Asked,
    state: &AppState,
    config: &Config,
) -> anyhow::Result<Router> {
    match asked.way {
        Way::Out => {
            let packer = out::Packer::new(state, config, asked);
            Ok(router.merge(http::out(packer, asked.clone())))
        }
        Way::In => {
            let desk = arrive::Desk::open(state, config, asked)?;
            Ok(http::within(router, desk, asked.clone()))
        }
    }
}
