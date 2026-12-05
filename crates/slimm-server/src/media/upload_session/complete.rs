// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Completing a session: hashing what it holds while one claim keeps every other request off it
//! until the bytes are placed and the answer remembered.

use std::io;

use uuid::Uuid;

use super::disk::{blocking, hash_file, read_status};
use super::{AppendError, Claim, DATA_FILE, FinishedUpload, Uploads, sealed};
use crate::media::blob_store::UploadedFile;

/// Holds a session while it is completed, so a part, a second completion or the sweep finds it busy
/// from the hash until the caller drops this, after placing it and remembering the attachment.
pub struct Completing {
    uploads: Uploads,
    id: Uuid,
    _claim: Claim,
}

impl Uploads {
    /// Claims session `id` for completing; [`AppendError::Busy`] while any other request holds it.
    pub async fn begin_completion(&self, id: Uuid) -> Result<Completing, AppendError> {
        drop(self.claim_gate.read().await);
        let claim = self.claim(id).ok_or(AppendError::Busy)?;
        Ok(Completing {
            uploads: self.clone(),
            id,
            _claim: claim,
        })
    }

    /// Holds every completion that has not claimed its session yet until the guard drops, so a
    /// test can finish another completion between a request's check of the session and its claim.
    #[doc(hidden)]
    pub async fn hold_completions(&self) -> tokio::sync::OwnedRwLockWriteGuard<()> {
        self.claim_gate.clone().write_owned().await
    }

    /// Whether a part or a completion holds session `id` right now.
    pub fn is_busy(&self, id: Uuid) -> bool {
        self.in_flight
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .contains(&id)
    }
}

impl Completing {
    /// Hashes the complete session and returns what the caller needs to decide whether to
    /// [`place`](Uploads::place) it. `None` when the session is missing or still short of its
    /// declared size. An `InvalidData` error means its stored bytes are damaged.
    pub async fn finish(&self) -> Result<Option<FinishedUpload>, AppendError> {
        let uploads = &self.uploads;
        let dir = uploads.session_dir(self.id);
        let status_dir = dir.clone();
        let Some((meta, held)) = blocking(move || read_status(&status_dir))
            .await
            .map_err(AppendError::Io)?
        else {
            return Ok(None);
        };
        if held != meta.size {
            return Ok(None);
        }
        let sealed_session = sealed::is_sealed(&dir);
        let received = if sealed_session {
            let keys = uploads.keys().map_err(AppendError::Io)?;
            let finalized = dir.clone();
            let data = blocking(move || sealed::finalize(&finalized, &keys))
                .await
                .map_err(AppendError::Io)?;
            UploadedFile::new(data, uploads.sealing.keys_arc())
        } else {
            UploadedFile::new(dir.join(DATA_FILE), None)
        };
        let running = uploads
            .take_running(self.id, held)
            .filter(|r| r.offset == held);
        if let (Some(running), false) = (running.as_ref(), sealed_session) {
            return Ok(Some(running.clone().finish()));
        }
        // A sealed session is re-read whole, so a damaged chunk fails here and not after publishing.
        let stored = blocking(move || hash_file(received.open_sync()?))
            .await
            .map_err(AppendError::Io)?;
        let mismatch = running.is_some_and(|r| r.finish().hex_id != stored.hex_id);
        if mismatch {
            return Err(AppendError::Io(io::Error::from(io::ErrorKind::InvalidData)));
        }
        Ok(Some(stored))
    }
}
