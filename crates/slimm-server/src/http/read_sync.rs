// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving an account's read marker and telling its other devices.

use super::AppState;
use super::error::ApiError;
use crate::ids::ChannelId;

/// Advances `user_id`'s marker in `channel_id` and fans the result out to that
/// account's own sessions, so a badge clears on every device and not only the
/// one that read. The frame carries the stored marker, which is monotonic and
/// clamped, not the requested `seq`. A mark that moves nothing publishes
/// nothing: the frame wakes every socket on the shared channel.
///
/// For a read the caller's own device made: when the marker moved, the account's other devices are
/// pushed too, so those not running clear the channel's notifications.
pub(super) async fn advance_announce_and_push(
    state: &AppState,
    ctx: &crate::store::SessionContext,
    channel_id: ChannelId,
    seq: i64,
) -> Result<(), ApiError> {
    let moved = crate::read_announce::advance_and_announce(
        &state.store,
        &state.hub,
        ctx.user_id,
        channel_id,
        seq,
    )
    .await?;
    if moved {
        state
            .push
            .notify_read(state.store.clone(), ctx.user_id, channel_id, ctx.device_id);
    }
    Ok(())
}
