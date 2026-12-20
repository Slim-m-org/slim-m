// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The player half of a watch session: checking what a bot states, and the
//! seek and per-title choices a member's call control use can resolve to.
//! See docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.

use super::AppState;
use super::error::ApiError;
use super::hidden_chars::is_hidden_char;
use crate::bot_ui::Surface;
use crate::ids::{ChannelId, UserId};
use crate::store::now_ms;
use crate::watch_player::WatchPlayer;

/// A week of film, the same ceiling a stated time has.
const GENERAL_CEILING_MS: i64 = 7 * 24 * 3600 * 1000;

/// A bot's player with the text rules applied, and every choice naming a
/// call control that bot registered.
pub(super) async fn checked_player(
    state: &AppState,
    bot: UserId,
    player: WatchPlayer,
) -> Result<WatchPlayer, ApiError> {
    let player = player
        .validate(is_hidden_char)
        .map_err(ApiError::BadRequest)?;
    for choice in &player.choices {
        let registered = state
            .store
            .bot_ui_entry(bot, Surface::CallControl, &choice.control_id)
            .await?;
        if registered.is_none() {
            return Err(ApiError::BadRequest(
                "a player choice names a control the bot has not registered",
            ));
        }
    }
    Ok(player)
}

/// The player of the bot's live session in this channel, when it has one.
pub(super) async fn live_player(
    state: &AppState,
    bot: UserId,
    channel: ChannelId,
) -> anyhow::Result<Option<(WatchPlayer, Option<i64>)>> {
    let session = state.store.watch_session(channel, now_ms()).await?;
    Ok(session.filter(|s| s.bot_user_id == bot).and_then(|s| {
        let player = serde_json::from_str(s.player.as_deref()?).ok()?;
        Some((player, s.duration_ms))
    }))
}

/// The target of a seek: whole milliseconds as decimal digits, within the
/// film (or the general ceiling when its length is unknown).
pub(super) fn seek_target(
    option_id: Option<&str>,
    duration_ms: Option<i64>,
) -> Result<String, ApiError> {
    const BAD: ApiError = ApiError::BadRequest("a seek needs a target in whole milliseconds");
    let raw = option_id.ok_or(BAD)?;
    if raw.is_empty() || raw.len() > 15 || !raw.bytes().all(|b| b.is_ascii_digit()) {
        return Err(BAD);
    }
    let ms: i64 = raw.parse().map_err(|_| BAD)?;
    if ms > duration_ms.unwrap_or(GENERAL_CEILING_MS) {
        return Err(ApiError::BadRequest("a seek target is past the end"));
    }
    Ok(raw.to_owned())
}
