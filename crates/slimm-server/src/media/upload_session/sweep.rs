// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The hourly pass over the sessions directory: drops what expired, seals what sealing left plain.

use std::io;

use uuid::Uuid;

use super::disk::{last_activity_ms, list_sessions, read_meta, remove_dir};
use super::{UPLOAD_SESSION_IDLE, UPLOAD_SESSION_TTL, Uploads, blocking, migrate, sealed};

impl Uploads {
    /// Removes sessions older than [`UPLOAD_SESSION_TTL`] and any entry
    /// without readable metadata, and seals idle plain sessions once sealing is on; returns how
    /// many were removed. One entry that cannot be handled never stops the pass.
    pub async fn sweep_expired(&self, now_ms: i64) -> io::Result<usize> {
        let dir = self.dir.clone();
        let in_flight = self.in_flight.clone();
        let running = self.running.clone();
        let cutoff = now_ms - UPLOAD_SESSION_TTL.as_millis() as i64;
        let removed = blocking(move || {
            let mut removed = 0;
            for entry in std::fs::read_dir(&dir)?.filter_map(Result::ok) {
                let path = entry.path();
                let id = path
                    .file_name()
                    .and_then(std::ffi::OsStr::to_str)
                    .and_then(|n| Uuid::parse_str(n).ok());
                let busy = id.is_some_and(|id| {
                    in_flight
                        .lock()
                        .unwrap_or_else(std::sync::PoisonError::into_inner)
                        .contains(&id)
                });
                let expired = read_meta(&path).is_none_or(|meta| meta.created_at < cutoff);
                if !expired || busy {
                    continue;
                }
                if let Err(err) = remove_dir(&path) {
                    tracing::warn!(error = %err, path = %path.display(), "could not remove an expired upload session");
                    continue;
                }
                if let Some(id) = id {
                    running
                        .lock()
                        .unwrap_or_else(std::sync::PoisonError::into_inner)
                        .remove(&id);
                }
                removed += 1;
            }
            Ok(removed)
        })
        .await?;
        self.seal_idle_plain_sessions(now_ms).await;
        Ok(removed)
    }

    async fn seal_idle_plain_sessions(&self, now_ms: i64) {
        let Some(keys) = self.sealing.upload_keys() else {
            return;
        };
        let dir = self.dir.clone();
        let idle_before = now_ms - UPLOAD_SESSION_IDLE.as_millis() as i64;
        let sessions = blocking(move || Ok(list_sessions(&dir)?.collect::<Vec<_>>())).await;
        for (path, meta) in sessions.unwrap_or_default() {
            let Some(id) = path
                .file_name()
                .and_then(std::ffi::OsStr::to_str)
                .and_then(|n| Uuid::parse_str(n).ok())
            else {
                continue;
            };
            let plain = !sealed::is_sealed(&path) || path.join(super::DATA_FILE).exists();
            if !plain || last_activity_ms(&path, &meta) >= idle_before {
                continue;
            }
            let Some(_claim) = self.claim(id) else {
                continue;
            };
            let keys = keys.clone();
            let target = path.clone();
            if let Err(err) = blocking(move || migrate::seal_plain_session(&target, keys)).await {
                tracing::warn!(error = %err, path = %path.display(), "could not seal a plain upload session");
            }
        }
    }
}
