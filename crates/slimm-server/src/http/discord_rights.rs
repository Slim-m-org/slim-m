// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot may do over the Discord-compatible API and nobody may over this server's own: the
//! few places where bots written for Discord count on a rule that differs. Each is explained in
//! docs/discord-compat/design.md, "Rights that differ".

use axum::http::request::Parts;

use super::in_process::is_inside;
use crate::permissions::Permissions;

/// The rights an overwrite names, as it is and as it shall be.
#[derive(Clone, Copy)]
pub(super) struct Rows {
    pub(super) before: (Permissions, Permissions),
    pub(super) after: (Permissions, Permissions),
}

impl Rows {
    /// Whether the new one denies nothing and keeps all that the old one allowed.
    fn only_give(self) -> bool {
        self.after.1 == Permissions::NONE && self.after.0.contains(self.before.0)
    }
}

/// Whether an overwrite on a person needs no rank above them, because it takes nothing from them.
/// Whether the bot holds what it gives is checked apart from this, as for everybody.
pub(super) fn gives_without_rank(parts: &Parts, rows: Rows) -> bool {
    is_inside(parts) && rows.only_give()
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
        assert!(gives((VIEW, SEND), (VIEW, NONE)));
        assert!(gives((VIEW, NONE), (VIEW.union(SEND), NONE)));
        assert!(!gives((NONE, NONE), (VIEW, SEND)));
        assert!(!gives((NONE, SEND), (VIEW, SEND)));
        assert!(!gives((VIEW.union(SEND), NONE), (VIEW, NONE)));
    }
}
