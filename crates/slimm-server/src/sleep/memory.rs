// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What only memory knows and a sleeping server puts in a file: the rooms of modules, private
//! answers of bots, files given to a bot, the ids of finished uploads, used-up limits, whom a
//! voice notice has just reached, and which channels no phone shows a notification for.

use std::fs;
use std::io::ErrorKind;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::note;
use crate::form_files::KeptFile;
use crate::http::module_rooms::KeptRoom;
use crate::media::KeptUpload;
use crate::private_messages::KeptAnswer;
use crate::ratelimit::KeptBudget;
use crate::state::AppState;
use crate::store::now_ms;

const NAME: &str = "asleep-memory";
const SEALED_FOR: &str = "what memory held";

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Memory {
    rooms: Vec<KeptRoom>,
    answers: Vec<KeptAnswer>,
    files: Vec<KeptFile>,
    uploads: Vec<KeptUpload>,
    limits: Vec<KeptBudget>,
    cleared_pushes: Vec<(Uuid, Uuid)>,
    notices: Vec<(Uuid, Uuid, i64)>,
}

impl Memory {
    fn of(state: &AppState) -> Self {
        let now = now_ms();
        Self {
            rooms: state.dock.kept_rooms(),
            answers: state.hub.private_messages().kept(now),
            files: state.hub.form_files().kept(now),
            uploads: state.media.uploads().completed().kept(now),
            limits: state.limiter.kept(),
            cleared_pushes: state.push.kept(),
            notices: state.voice.notice_windows().kept(now),
        }
    }

    fn is_empty(&self) -> bool {
        self.rooms.is_empty()
            && self.answers.is_empty()
            && self.files.is_empty()
            && self.uploads.is_empty()
            && self.limits.is_empty()
            && self.cleared_pushes.is_empty()
            && self.notices.is_empty()
    }
}

/// Writes it down, sealed, since private answers are kept out of the database for a reason.
/// Whatever fails to be written ends as it does with a restart.
pub(super) fn keep(state: &AppState, database_path: &str) -> anyhow::Result<()> {
    let memory = Memory::of(state);
    let path = note::beside(database_path, NAME);
    if memory.is_empty() {
        let _ = fs::remove_file(path);
        return Ok(());
    }
    let plain = serde_json::to_string(&memory)?;
    let sealed = state.store.seal_for_door(SEALED_FOR, &plain)?;
    note::write(&path, sealed.as_bytes())?;
    Ok(())
}

pub(super) fn restore(state: &AppState, database_path: &str) {
    let path = note::beside(database_path, NAME);
    let read = match fs::read_to_string(&path) {
        Err(error) if error.kind() == ErrorKind::NotFound => return,
        read => read,
    };
    let opened = read.map_err(anyhow::Error::from).and_then(|sealed| {
        let plain = state.store.open_from_door(SEALED_FOR, &sealed)?;
        Ok(serde_json::from_str::<Memory>(&plain)?)
    });
    match opened {
        Ok(memory) => {
            state.dock.open_kept_rooms(memory.rooms, now_ms());
            let answers = state.hub.private_messages();
            answers.put_back(memory.answers, &state.link_previews);
            state.hub.form_files().put_back(memory.files);
            let completed = state.media.uploads().completed();
            completed.put_back(memory.uploads);
            state.limiter.put_back(memory.limits, now_ms());
            state.push.put_back(memory.cleared_pushes);
            state.voice.notice_windows().put_back(memory.notices);
        }
        Err(error) => {
            tracing::warn!(
                error = format!("{error:#}"),
                "what memory held before the sleep is lost"
            );
        }
    }
    // Gone before the first input, so a later crash cannot bring an old state back.
    let _ = fs::remove_file(path);
}
