// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who an overwrite write affects and could already view each channel it changes, resolved
//! before it lands, and the `OverwriteChanged` per channel after; a lobby's rooms change with it.

use std::collections::hash_map::Entry;
use std::collections::{BTreeSet, HashMap};
use std::sync::Arc;

use super::AppState;
use super::error::ApiError;
use super::overwrites::Target;
use crate::hub::Event;
use crate::ids::{ChannelId, RoleId, UserId};
use crate::permissions::Permissions;
use crate::store::Crowd;

/// Each of `channels` and every live room following one of them (decision 0065), with who
/// `targets` affect there and could already view it.
pub(super) async fn visible_before(
    state: &AppState,
    channels: &[ChannelId],
    targets: &[Target],
) -> Result<Vec<(ChannelId, Vec<UserId>)>, ApiError> {
    let mut places = Vec::with_capacity(channels.len());
    for &channel in channels {
        places.push((channel, targets.to_vec()));
        for room in state.store.live_rooms_of(channel).await? {
            // The copy replaces every row a room holds, any edit of its own included.
            let own = state.store.channel_overwrites(room).await?;
            let own = own.iter().map(|o| target_of(&o.target_type, o.target_id));
            places.push((room, targets.iter().copied().chain(own).collect()));
        }
    }
    // Everybody is read once, not per channel: whoever asks here keeps others from writing.
    let mut affected = HashMap::new();
    for &target in places.iter().flat_map(|(_, targets)| targets) {
        if let Entry::Vacant(new) = affected.entry(target) {
            new.insert(affected_by(state, target).await?);
        }
    }
    let of = |targets: &[Target]| {
        let users = targets.iter().flat_map(|target| &affected[target]).copied();
        users
            .collect::<BTreeSet<_>>()
            .into_iter()
            .collect::<Vec<_>>()
    };
    let everybody = of(&affected.keys().copied().collect::<Vec<_>>());
    let crowd = Crowd::of(&everybody);
    let mut out = Vec::with_capacity(places.len());
    for (channel, targets) in places {
        let among = of(&targets);
        let holders = crowd.holders(&state.store, channel, &among, Permissions::VIEW_CHANNEL);
        out.push((channel, holders.await?));
    }
    Ok(out)
}

pub(super) fn publish_changed(state: &AppState, before: Vec<(ChannelId, Vec<UserId>)>) {
    for (channel_id, previously_visible_to) in before {
        state.hub.publish(Event::OverwriteChanged {
            channel_id,
            previously_visible_to: Arc::new(previously_visible_to),
        });
    }
}

/// Who this overwrite affects, resolved before the write lands.
///
/// See [`Event::OverwriteChanged`] for why the event needs it: the ordinary
/// per-viewer check runs after the change, so the people whose access it just
/// removed are exactly the ones it would exclude.
async fn affected_by(state: &AppState, target: Target) -> Result<Vec<UserId>, ApiError> {
    Ok(match target {
        Target::Member(user_id) => vec![user_id],
        Target::Role(role_id) => match state.store.role(role_id).await? {
            // `@everyone` has no `member_roles` rows; it applies to every live member.
            Some(role) if role.is_everyone => state.store.all_live_user_ids().await?,
            _ => state.store.members_with_role(role_id).await?,
        },
    })
}

/// The target a stored overwrite row names.
pub(super) fn target_of(kind: &str, id: uuid::Uuid) -> Target {
    match kind {
        "member" => Target::Member(UserId(id)),
        _ => Target::Role(RoleId(id)),
    }
}
