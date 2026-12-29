// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether the next call in a channel is end-to-end encrypted, and who may come into one that is
//! (docs/call-encryption.md, sections 6 to 8). Asked by the join itself, by a moderator's move and by the AFK timeout.

use super::{Mode, NormalBecause, VoiceService};
use crate::config::EncryptedCalls;
use crate::ids::{ChannelId, UserId};
use crate::store::{Channel, DM_CHANNEL_KIND, Store};

/// Why somebody cannot take part in an encrypted call.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum KeptOut {
    Bot,
    /// Their app cannot encrypt.
    App,
    Full,
}

/// Somebody who wants into a call, or is about to be sent there.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Newcomer {
    pub user_id: UserId,
    pub is_bot: bool,
    pub can_encrypt: bool,
}

/// What the next call here is to be, for an app that can encrypt.
pub(crate) async fn wanted(
    store: &Store,
    voice: &VoiceService,
    channel: &Channel,
) -> anyhow::Result<Mode> {
    let is_wanted = channel.kind == DM_CHANNEL_KIND
        || channel.call_encrypted && voice.encrypted_calls().level() == EncryptedCalls::All;
    if !is_wanted {
        return Ok(Some(NormalBecause::Channel));
    }
    if !store.encrypted_calls_allowed().await? {
        return Ok(Some(NormalBecause::Space));
    }
    Ok(None)
}

/// What keeps `who` out of a call of `mode` on `channel`, with `coming` others on their way there.
pub(crate) fn kept_out(
    voice: &VoiceService,
    channel: ChannelId,
    mode: Mode,
    who: Newcomer,
    coming: usize,
) -> Option<KeptOut> {
    if mode.is_some() {
        return None;
    }
    if who.is_bot {
        return Some(KeptOut::Bot);
    }
    if !who.can_encrypt {
        return Some(KeptOut::App);
    }
    let has_room = voice
        .encrypted_calls()
        .has_room(channel, who.user_id, coming);
    (!has_room).then_some(KeptOut::Full)
}
