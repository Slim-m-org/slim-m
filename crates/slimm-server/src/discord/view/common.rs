// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a translation reads that is the same whichever bot it is for.
//!
//! A request has one to itself. The sessions that tell of the same event share one, so a
//! message costs the same reads however many bots are told of it.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;
use tokio::sync::OnceCell;
use uuid::Uuid;

use super::shown::Shown;
use crate::discord::native::dto::{Message, Person};
use crate::ids::UserId;
use crate::store::{CustomEmoji, DiscordRights, Role, VoiceSilence};

type Members = HashMap<UserId, Arc<OnceCell<Option<Member>>>>;

#[derive(Default)]
pub(crate) struct Common {
    pub(super) guild_id: OnceCell<Snowflake>,
    pub(super) roles: OnceCell<Vec<Role>>,
    pub(super) bot_rights: OnceCell<HashMap<UserId, DiscordRights>>,
    pub(super) emoji: OnceCell<Vec<CustomEmoji>>,
    pub(super) silences: OnceCell<HashMap<UserId, VoiceSilence>>,
    people: Mutex<HashMap<Uuid, Option<Arc<Person>>>>,
    members: Mutex<Members>,
    /// The message an event is about, as first read again and as first translated.
    pub(super) read: OnceCell<Option<Message>>,
    pub(super) shown: OnceCell<Shown>,
}

impl Common {
    pub(super) fn people(&self) -> MutexGuard<'_, HashMap<Uuid, Option<Arc<Person>>>> {
        self.people.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Where this person is kept as a member once somebody has read them.
    pub(super) fn member(&self, id: UserId) -> Arc<OnceCell<Option<Member>>> {
        let mut members = self.members.lock().unwrap_or_else(PoisonError::into_inner);
        members.entry(id).or_default().clone()
    }
}
