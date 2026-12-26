// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The answered DM call each channel has going, so its record can be given a length when it ends.
//!
//! In memory like its siblings; a call still going is taken up again at startup.

use std::collections::HashMap;
use std::collections::hash_map::Entry;
use std::sync::{Arc, Mutex};

use crate::ids::{ChannelId, MessageId};

/// The record an answered call left in its DM, and when the call was answered.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OpenCall {
    pub message_id: MessageId,
    pub answered_at_ms: i64,
}

#[derive(Clone, Default)]
pub struct OpenCalls {
    state: Arc<Mutex<HashMap<ChannelId, OpenCall>>>,
}

impl OpenCalls {
    /// Notes that `channel_id` has a call going whose record is `call`, handing back the one it
    /// takes over from: answered again before everyone had left.
    #[must_use]
    pub fn begin(&self, channel_id: ChannelId, call: OpenCall) -> Option<OpenCall> {
        self.lock().insert(channel_id, call)
    }

    /// Takes up a call from before a restart, unless `channel_id` has one going already.
    pub fn resume(&self, channel_id: ChannelId, call: OpenCall) -> bool {
        match self.lock().entry(channel_id) {
            Entry::Occupied(_) => false,
            Entry::Vacant(slot) => {
                slot.insert(call);
                true
            }
        }
    }

    /// Takes the call going in `channel_id`, so only the end that finds it finishes it.
    pub fn take(&self, channel_id: ChannelId) -> Option<OpenCall> {
        self.lock().remove(&channel_id)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<ChannelId, OpenCall>> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}
