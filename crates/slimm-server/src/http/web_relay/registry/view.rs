// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The read-only picture of a channel's rooms that the web app list serves.

use std::collections::HashMap;

use super::Relay;
use crate::ids::{ChannelId, UserId};

/// One room as the list shows it: the live players and the session's bounds.
pub(crate) struct RoomView {
    pub(crate) players: Vec<UserId>,
    pub(crate) started_at_ms: Option<i64>,
    pub(crate) last_ended_at_ms: Option<i64>,
}

impl Relay {
    /// Who is connected in each module's room in `channel`, and when its sessions began and ended.
    pub(crate) fn sessions_in(&self, channel: ChannelId) -> HashMap<String, RoomView> {
        let inner = self.lock();
        let mut out: HashMap<String, RoomView> = HashMap::new();
        for (key, ended) in &inner.vacated {
            if key.channel_id != channel {
                continue;
            }
            out.insert(
                key.module_id.clone(),
                RoomView {
                    players: Vec::new(),
                    started_at_ms: inner.last_started.get(key).copied(),
                    last_ended_at_ms: Some(*ended),
                },
            );
        }
        for (key, room) in inner.rooms.iter().filter(|(k, _)| k.channel_id == channel) {
            let players: Vec<UserId> = room
                .seats
                .iter()
                .filter(|s| s.conn.is_some())
                .map(|s| s.user)
                .collect();
            let ended = out
                .get(&key.module_id)
                .and_then(|v| v.last_ended_at_ms)
                .filter(|e| *e >= room.started_at_ms);
            out.insert(
                key.module_id.clone(),
                RoomView {
                    players,
                    started_at_ms: Some(room.started_at_ms),
                    last_ended_at_ms: ended,
                },
            );
        }
        out
    }
}
