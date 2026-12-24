// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may know of which invite, and of the channel it was made for.

use std::collections::HashMap;

use super::invite_scope;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{Invite, InviteScope};

async fn scope_of(state: &AppState, user: UserId) -> anyhow::Result<InviteScope> {
    let scope = invite_scope(state, user).await;
    scope.map_err(|_| anyhow::anyhow!("could not tell which invites a member sees"))
}

/// Whether `user` is shown everybody's invites, and not only their own.
pub(crate) async fn sees_every_invite(state: &AppState, user: UserId) -> anyhow::Result<bool> {
    Ok(scope_of(state, user).await?.creator.is_none())
}

/// Whether `user` would find `code` in the list of invites, ended or not.
pub(crate) async fn may_see_invite(
    state: &AppState,
    user: UserId,
    code: &str,
) -> anyhow::Result<bool> {
    let scope = scope_of(state, user).await?;
    state.store.invite_exists(code, scope).await
}

/// Takes out the channels `user` does not see, for the id alone says that there is one.
pub(super) async fn without_hidden_channels(
    state: &AppState,
    user: UserId,
    invites: &mut [Invite],
) -> Result<(), ApiError> {
    let mut seen: HashMap<ChannelId, bool> = HashMap::new();
    for invite in invites {
        let Some(id) = invite.channel_id else {
            continue;
        };
        let sees = match seen.get(&id) {
            Some(sees) => *sees,
            None => {
                let held = Permissions::VIEW_CHANNEL;
                state.store.has_permission(user, id, held).await?
            }
        };
        seen.insert(id, sees);
        if !sees {
            invite.channel_id = None;
        }
    }
    Ok(())
}
