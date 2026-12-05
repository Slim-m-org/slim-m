// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The hourly pass over the sessions directory: drops what expired, seals what sealing left plain.

use std::io;

use super::disk::{abandoned_empty, last_activity_ms, list_sessions, read_meta, remove_dir};
use super::{
    UPLOAD_SESSION_IDLE, UPLOAD_SESSION_TTL, Uploads, blocking, migrate, sealed, session_id,
};

impl Uploads {
    /// Removes sessions older than [`UPLOAD_SESSION_TTL`], any entry without readable metadata,
    /// and an empty session idle past [`UPLOAD_SESSION_IDLE`], and seals idle plain sessions once
    /// sealing is on; returns how many were removed. One entry that cannot be handled never stops
    /// the pass.
    pub async fn sweep_expired(&self, now_ms: i64) -> io::Result<usize> {
        let dir = self.dir.clone();
        let in_flight = self.in_flight.clone();
        let running = self.running.clone();
        let cutoff = now_ms - UPLOAD_SESSION_TTL.as_millis() as i64;
        let idle_cutoff = now_ms - UPLOAD_SESSION_IDLE.as_millis() as i64;
        let removed = blocking(move || {
            let mut removed = 0;
            for entry in std::fs::read_dir(&dir)?.filter_map(Result::ok) {
                let path = entry.path();
                let id = session_id(&path);
                let busy = id.is_some_and(|id| {
                    in_flight
                        .lock()
                        .unwrap_or_else(std::sync::PoisonError::into_inner)
                        .contains(&id)
                });
                let expired = read_meta(&path).is_none_or(|meta| {
                    meta.created_at < cutoff || abandoned_empty(&path, &meta, idle_cutoff)
                });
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
        let idle_before = now_ms - UPLOAD_SESSION_IDLE.as_millis() as i64;
        self.seal_plain_sessions(Some(idle_before)).await;
        Ok(removed)
    }

    /// Seals the plain sessions left from before sealing was on, with no idle wait: nothing can
    /// be appending to one yet, and a crash may have left plain bytes beside a sealed copy.
    pub async fn seal_plain_sessions_at_startup(&self) {
        self.seal_plain_sessions(None).await;
    }

    /// Seals each plain session idle since before `idle_before` (any, when `None`), and removes
    /// the plain leftover of a sealed one, whose sealed copy is complete.
    async fn seal_plain_sessions(&self, idle_before: Option<i64>) {
        let dir = self.dir.clone();
        let sessions = blocking(move || Ok(list_sessions(&dir)?.collect::<Vec<_>>())).await;
        for (path, meta) in sessions.unwrap_or_default() {
            let Some(id) = session_id(&path) else {
                continue;
            };
            let leftover = sealed::is_sealed(&path) && path.join(super::DATA_FILE).exists();
            let plain_only = !sealed::is_sealed(&path);
            let idle = idle_before.is_none_or(|before| last_activity_ms(&path, &meta) < before);
            if !(leftover || (plain_only && idle)) {
                continue;
            }
            let Some(keys) = self.sealing.upload_keys() else {
                continue;
            };
            let Some(_claim) = self.claim(id) else {
                continue;
            };
            let target = path.clone();
            if let Err(err) = blocking(move || migrate::seal_plain_session(&target, keys)).await {
                tracing::warn!(error = %err, path = %path.display(), "could not seal a plain upload session");
            }
        }
    }
}
