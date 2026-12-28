// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files given to a bot as a sleeping server writes them down.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::{FormFile, FormFiles};
use crate::ids::{ChannelId, SessionId, UserId};

/// A [`FormFile`] with plain ids.
#[derive(Serialize, Deserialize)]
pub(crate) struct KeptFile {
    bot: Uuid,
    session: Uuid,
    person: Uuid,
    channel: Uuid,
    id: String,
    name: String,
    sent_at: i64,
    kept_until: i64,
}

impl From<&FormFile> for KeptFile {
    fn from(file: &FormFile) -> Self {
        Self {
            bot: file.bot.0,
            session: file.session.0,
            person: file.person.0,
            channel: file.channel.0,
            id: file.id.clone(),
            name: file.name.clone(),
            sent_at: file.sent_at,
            kept_until: file.kept_until,
        }
    }
}

impl From<KeptFile> for FormFile {
    fn from(file: KeptFile) -> Self {
        Self {
            bot: UserId(file.bot),
            session: SessionId(file.session),
            person: UserId(file.person),
            channel: ChannelId(file.channel),
            id: file.id,
            name: file.name,
            sent_at: file.sent_at,
            kept_until: file.kept_until,
        }
    }
}

impl FormFiles {
    /// Every file its bot may still fetch at `now`.
    pub(crate) fn kept(&self, now: i64) -> Vec<KeptFile> {
        let shelf = self.shelf();
        let live = shelf.held.iter().filter(|file| file.expires_at() > now);
        live.map(KeptFile::from).collect()
    }

    /// Holds them again, in the order of [`Self::kept`].
    pub(crate) fn put_back(&self, files: Vec<KeptFile>) {
        let files = files.into_iter().map(FormFile::from);
        self.shelf().held.extend(files);
    }
}
