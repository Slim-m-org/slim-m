// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot may do over the Discord-compatible API and nobody may over this server's own: the
//! few places where bots written for Discord count on a rule that differs. Each is explained in
//! docs/discord-compat/design.md, "Rights that differ".

use axum::http::request::Parts;

use super::AppState;
use super::error::ApiError;
use super::extract::require_base_permission;
use super::in_process::is_inside;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;

/// The rights an overwrite names, as it is and as it shall be.
#[derive(Clone, Copy)]
pub(super) struct Rows {
    pub(super) before: (Permissions, Permissions),
    pub(super) after: (Permissions, Permissions),
}

impl Rows {
    /// Whether nothing is denied before or after, and all that was allowed still is. Lifting what
    /// somebody denied is taking their row away, which needs the rank too.
    fn only_give(self) -> bool {
        self.before.1.union(self.after.1) == Permissions::NONE
            && self.after.0.contains(self.before.0)
    }
}

/// Whether an overwrite on a person needs no rank above them, because it takes nothing from them.
/// Whether the bot holds what it gives is checked apart from this, as for everybody.
pub(super) fn gives_without_rank(parts: &Parts, rows: Rows) -> bool {
    is_inside(parts) && rows.only_give()
}

/// Refuses whoever may not manage webhooks and answers what the others hold in the whole server:
/// that is for those who manage the server, and through the compatible API also for a bot
/// that was approved for it.
pub(super) async fn require_webhook_manager(
    state: &AppState,
    parts: &Parts,
    caller: UserId,
) -> Result<Permissions, ApiError> {
    if !is_inside(parts) {
        return require_base_permission(state, caller, Permissions::MANAGE_SERVER).await;
    }
    match state.store.manages_webhooks(caller).await? {
        true => Ok(state.store.base_permissions(caller).await?),
        false => Err(ApiError::Forbidden),
    }
}

/// Whether `caller`, who holds `held` there, may lock this thread they see: natively for those who
/// manage channels, and through the compatible API also for a bot that was approved to manage threads.
pub(super) async fn may_manage_thread(
    state: &AppState,
    parts: &Parts,
    (caller, held): (UserId, Permissions),
    thread: ChannelId,
) -> Result<bool, ApiError> {
    Ok(match is_inside(parts) {
        true => state.store.manages_threads(caller, thread).await?,
        false => held.contains(Permissions::MANAGE_CHANNELS),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const VIEW: Permissions = Permissions::VIEW_CHANNEL;
    const SEND: Permissions = Permissions::SEND_MESSAGES;
    const NONE: Permissions = Permissions::NONE;

    #[test]
    fn an_overwrite_only_gives_when_it_denies_and_drops_nothing() {
        let gives = |before, after| Rows { before, after }.only_give();
        assert!(gives((NONE, NONE), (VIEW, NONE)));
        assert!(gives((VIEW, NONE), (VIEW.union(SEND), NONE)));
        assert!(!gives((NONE, NONE), (VIEW, SEND)));
        assert!(!gives((NONE, SEND), (VIEW, SEND)));
        assert!(!gives((VIEW, SEND), (VIEW, NONE)));
        assert!(!gives((VIEW.union(SEND), NONE), (VIEW, NONE)));
    }
}
