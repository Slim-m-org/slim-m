// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Opening a session under an id the client chose, and counting what a member holds open.
//!
//! The client picks the id so a create whose answer was lost can be repeated: the repeat finds
//! the session the first attempt made instead of opening a second one.

use std::io;

use uuid::Uuid;

use super::disk::{abandoned_empty, list_sessions, read_status};
use super::{AppendError, DATA_FILE, META_FILE, UPLOAD_SESSION_IDLE, UploadMeta, Uploads};
use super::{blocking, sealed};

/// What [`Uploads::open`] found at the id it was given.
#[derive(Debug)]
pub enum Opened {
    /// A new, empty session.
    Created,
    /// A session already open under this id: its metadata and how many bytes it holds.
    Existing(UploadMeta, u64),
}

impl Uploads {
    /// Opens a session under a fresh id.
    pub async fn create(&self, meta: UploadMeta) -> io::Result<Uuid> {
        let id = Uuid::now_v7();
        match self.open(id, meta).await {
            Ok(_) => Ok(id),
            Err(AppendError::Io(err)) => Err(err),
            Err(other) => Err(io::Error::other(format!("{other:?}"))),
        }
    }

    /// Opens session `id`, or reports the one already there, whoever it belongs to.
    ///
    /// Holds the session's claim throughout, so two opens of one id never both write it and the
    /// sweep never takes a directory whose metadata is not written yet.
    pub async fn open(&self, id: Uuid, meta: UploadMeta) -> Result<Opened, AppendError> {
        let _claim = self.claim(id).ok_or(AppendError::Busy)?;
        let dir = self.session_dir(id);
        let existing = dir.clone();
        if let Some((meta, held)) = blocking(move || read_status(&existing))
            .await
            .map_err(AppendError::Io)?
        {
            return Ok(Opened::Existing(meta, held));
        }
        let json = serde_json::to_vec(&meta).map_err(|e| AppendError::Io(io::Error::other(e)))?;
        let seal = self.sealing.upload_keys().is_some();
        blocking(move || {
            super::disk::remove_dir(&dir)?;
            std::fs::create_dir_all(&dir)?;
            if seal {
                sealed::create(&dir)?;
            } else {
                std::fs::File::create(dir.join(DATA_FILE))?;
            }
            std::fs::write(dir.join(META_FILE), json)
        })
        .await
        .map_err(AppendError::Io)?;
        Ok(Opened::Created)
    }

    /// How many sessions `user_id` holds open, leaving out one that never received a byte and
    /// has gone [`UPLOAD_SESSION_IDLE`] without one, which only a client that gave up leaves.
    pub async fn open_sessions_for(&self, user_id: String, now_ms: i64) -> io::Result<usize> {
        let dir = self.dir.clone();
        let in_flight = self.in_flight.clone();
        let idle_cutoff = now_ms - UPLOAD_SESSION_IDLE.as_millis() as i64;
        blocking(move || {
            Ok(list_sessions(&dir)?
                .filter(|(_, meta)| meta.user_id == user_id)
                .filter(|(path, meta)| {
                    let writing = super::session_id(path).is_some_and(|id| {
                        in_flight
                            .lock()
                            .unwrap_or_else(std::sync::PoisonError::into_inner)
                            .contains(&id)
                    });
                    writing || !abandoned_empty(path, meta, idle_cutoff)
                })
                .count())
        })
        .await
    }
}
