// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where a watch party's player stands.

use crate::ids::{ChannelId, UserId};

/// The room's watch position, re-sampled by the bot running the watch party about every
/// 5 seconds and on every play, pause or seek.
///
/// Ephemeral by the reasons [`super::CanvasEvent::CursorMoved`] gives: no `seq`, never persisted,
/// and a receiver that misses one is corrected by the next. The durable copy is `watch_sessions`,
/// which a late joiner or a reconnect reads over REST. `ended` marks the bot's own end of the
/// session; a bot that just stops ticking is over once the session's lifetime passes, so a
/// receiver still treats silence as the end. `bot_user_id` and the epoch together name which
/// session this belongs to.
#[derive(Debug, Clone)]
pub struct WatchTickNews {
    pub channel_id: ChannelId,
    pub bot_user_id: UserId,
    pub ended: bool,
    pub item_id: String,
    pub playing: bool,
    pub position_ms: i64,
    pub sampled_at_ms: i64,
    pub epoch: i64,
    pub revision: i64,
}
