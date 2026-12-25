// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK timeout sweep: members of a call who have not spoken for the space's timeout are
//! moved to its AFK channel or disconnected, as the admin chose.

use std::time::{Duration, Instant};

use super::spawn_while_busy;
use crate::hub::{Event, Hub, VoiceRemovalReason};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{AfkAction, AfkSettings, Channel, Store};
use crate::voice::{VoiceService, finish_answered_call};

/// How often silent members are looked for; a timeout is honoured to within this much.
const AFK_SWEEP_INTERVAL: Duration = Duration::from_secs(15);

/// What a move toast calls the mover, since nobody moved the member by hand.
const AFK_MOVER_NAME: &str = "The AFK timeout";

pub(crate) fn spawn_afk_sweep(store: Store, voice: VoiceService, hub: Hub) {
    let alarm = voice.afk().alarm().clone();
    let tracked = voice.clone();
    spawn_while_busy(
        AFK_SWEEP_INTERVAL,
        alarm,
        move || !tracked.afk().is_empty(),
        move || {
            let (store, voice, hub) = (store.clone(), voice.clone(), hub.clone());
            async move { afk_pass_at(&store, &voice, &hub, Instant::now()).await }
        },
    );
}

/// One pass of the AFK sweep as of `now`.
pub async fn afk_pass_at(store: &Store, voice: &VoiceService, hub: &Hub, now: Instant) {
    let settings = match store.afk_settings().await {
        Ok(settings) => settings,
        Err(err) => {
            tracing::warn!(%err, "could not read the afk settings");
            return;
        }
    };
    let off = settings.timeout_minutes == 0;
    for (user, channel, _) in voice.afk().tracked() {
        if !voice.has_heartbeat(user, channel) || Some(channel) == settings.channel_id {
            voice.afk().forget(user, channel);
        } else if off {
            // Kept with a fresh clock, so a timeout turned on mid-call counts from then.
            voice.afk().touch_at(user, channel, now);
        }
    }
    if off {
        return;
    }
    let timeout = Duration::from_secs(settings.timeout_minutes as u64 * 60);
    for (user, channel) in voice.afk().overdue_at(timeout, now) {
        match still_silent(voice, user, channel).await {
            Silence::Unknown => {}
            Silence::Excused => voice.afk().touch_at(user, channel, now),
            Silence::Gone => voice.afk().forget(user, channel),
            Silence::Idle => act(store, voice, hub, settings, user, channel).await,
        }
    }
}

enum Silence {
    /// The SFU could not say, so nothing is done this pass.
    Unknown,
    /// Sharing a screen or showing a camera is not idle.
    Excused,
    /// No longer on the call.
    Gone,
    Idle,
}

async fn still_silent(voice: &VoiceService, user: UserId, channel: ChannelId) -> Silence {
    let Ok(listing) = voice.list_participants(channel).await else {
        return Silence::Unknown;
    };
    match listing.into_iter().find(|p| p.user_id == user) {
        None => Silence::Gone,
        Some(p) if p.is_sharing_screen || p.has_video => Silence::Excused,
        Some(_) => Silence::Idle,
    }
}

async fn act(
    store: &Store,
    voice: &VoiceService,
    hub: &Hub,
    settings: AfkSettings,
    user: UserId,
    from: ChannelId,
) {
    let destination = match settings.action {
        AfkAction::Move => move_destination(store, voice, user, from).await,
        AfkAction::Disconnect => None,
    };
    // Tracking stays until the SFU lets them go, so the next pass tries again.
    if let Err(err) = voice.remove_from_room(from, user).await {
        tracing::warn!(?err, %from, "could not take an idle member out of their call");
        return;
    }
    voice.afk().forget(user, from);
    if voice.forget_heartbeat_reporting_removed(user, from) {
        hub.publish(Event::VoiceActivityChanged { channel_id: from });
    }
    let moved = destination.is_some();
    match destination {
        Some(to) => hub.publish(Event::VoiceMoved {
            user_id: user,
            from_channel_id: from,
            to_channel_id: to.id,
            to_channel_name: to.name,
            moved_by_id: user,
            moved_by_name: AFK_MOVER_NAME.to_owned(),
        }),
        None => hub.publish(Event::VoiceRemoved {
            user_id: user,
            channel_id: from,
            reason: VoiceRemovalReason::AfkTimeout,
        }),
    }
    tracing::info!(%from, moved, "an idle member left their call");
    // Their own hangup finds no heartbeat to forget, so nothing later would end the call.
    finish_answered_call(store, hub, voice, from).await;
}

/// The AFK channel when this member may be put there now; otherwise they are disconnected.
async fn move_destination(
    store: &Store,
    voice: &VoiceService,
    user: UserId,
    from: ChannelId,
) -> Option<Channel> {
    let to = store.afk_channel().await.ok().flatten()?;
    if to.id == from {
        return None;
    }
    let held = store.permissions_in_channel(user, to.id).await.ok()?;
    if !held.contains(Permissions::VIEW_CHANNEL.union(Permissions::CONNECT)) {
        return None;
    }
    let seated = voice.list_participants(to.id).await.ok()?.len() as i64;
    (to.room.user_limit == 0 || seated < to.room.user_limit).then_some(to)
}
