// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling every client when Space ownership passes on, wherever the hand-off happened.

use super::AppState;
use crate::hub::Event;
use crate::ids::UserId;
use crate::store::{Handoff, Turn};

/// The Space owner, handing ownership on first when the stored one is gone.
pub(in crate::http) async fn settled_owner(state: &AppState) -> anyhow::Result<Option<UserId>> {
    let ownership = state.store.settle_space_owner().await?;
    announce_handoff(state, ownership.handoff);
    Ok(ownership.owner)
}

/// Takes the turn to write before a rule about rank or a row that is there is judged, so that
/// neither changes until the answer is stored. Everything after it goes by the state it answers,
/// which reads through [`Turn::store`].
pub(in crate::http) async fn turn_to_judge(state: &AppState) -> anyhow::Result<(AppState, Turn)> {
    // Naming an heir is a write, which in the turn would wait for the turn itself.
    settled_owner(state).await?;
    let turn = state.store.turn().await?;
    let store = turn.store().clone();
    Ok((
        AppState {
            store,
            ..state.clone()
        },
        turn,
    ))
}

/// [`turn_to_judge`] for what only the owner of the Space may change; `None` if that is no longer
/// `user`.
pub(crate) async fn turn_of_owner(state: &AppState, user: UserId) -> anyhow::Result<Option<Turn>> {
    let (judge, turn) = turn_to_judge(state).await?;
    let owner = settled_owner(&judge).await?;
    Ok((owner == Some(user)).then_some(turn))
}

/// The heir's profile now reads `is_owner`, their permissions moved, and a timeout on them ended.
pub(in crate::http) fn announce_handoff(state: &AppState, handoff: Option<Handoff>) {
    let Some(Handoff {
        heir,
        lifted_timeout,
    }) = handoff
    else {
        return;
    };
    if lifted_timeout {
        state.hub.publish(Event::MemberTimeoutChanged {
            user_id: heir,
            until: None,
        });
    }
    state.hub.publish(Event::ProfileChanged(heir));
    state.hub.publish(Event::OwnerChanged(heir));
}
