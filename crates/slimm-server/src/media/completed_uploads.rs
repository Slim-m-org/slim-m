// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which attachment a finished upload session became, kept briefly so a lost response can be replayed.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::store::now_ms;

/// How long a finished session's id still answers a repeated completion.
const RETENTION_MS: i64 = 10 * 60 * 1000;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Completed {
    user_id: String,
    attachment_id: String,
    at: i64,
}

impl Completed {
    fn is_remembered(&self, now: i64) -> bool {
        now - self.at < RETENTION_MS
    }
}

/// A finished session as it is written down while the server sleeps.
#[derive(Serialize, Deserialize)]
pub(crate) struct KeptUpload(Uuid, Completed);

#[derive(Debug, Clone, Default)]
pub struct CompletedUploads(Arc<Mutex<HashMap<Uuid, Completed>>>);

impl CompletedUploads {
    fn lock(&self) -> MutexGuard<'_, HashMap<Uuid, Completed>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn remember(&self, id: Uuid, user_id: String, attachment_id: String) {
        let at = now_ms();
        let mut completed = self.lock();
        completed.retain(|_, done| done.is_remembered(at));
        completed.insert(
            id,
            Completed {
                user_id,
                attachment_id,
                at,
            },
        );
    }

    /// The attachment `user_id`'s finished session `id` became, while it is still remembered.
    pub fn attachment(&self, id: Uuid, user_id: &str) -> Option<String> {
        let completed = self.lock();
        let done = completed.get(&id)?;
        (done.user_id == user_id && done.is_remembered(now_ms()))
            .then(|| done.attachment_id.clone())
    }

    pub(crate) fn kept(&self, now: i64) -> Vec<KeptUpload> {
        let completed = self.lock();
        let live = completed.iter().filter(|(_, done)| done.is_remembered(now));
        live.map(|(id, done)| KeptUpload(*id, done.clone()))
            .collect()
    }

    pub(crate) fn put_back(&self, uploads: Vec<KeptUpload>) {
        let uploads = uploads.into_iter().map(|KeptUpload(id, done)| (id, done));
        self.lock().extend(uploads);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_put_back_is_forgotten_when_it_would_have_been() {
        let (id, before) = (Uuid::now_v7(), CompletedUploads::default());
        before.remember(id, "ann".to_owned(), "a".to_owned());
        let after = CompletedUploads::default();
        after.put_back(before.kept(now_ms()));
        assert_eq!(after.attachment(id, "ann").as_deref(), Some("a"));
        assert!(after.attachment(id, "ben").is_none());
        assert!(before.kept(now_ms() + RETENTION_MS).is_empty());
    }
}
