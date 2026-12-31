// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK timeout sweep: members of a call who have not spoken for the space's timeout are
//! moved to its AFK channel or disconnected, as the admin chose.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use super::spawn_while_busy;
use crate::http::voice_sent::{Askers, Sent, turned_away};
use crate::hub::{Event, Hub, VoiceRemovalReason};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::state::AppState;
use crate::store::{AfkAction, AfkSettings, Store, now_ms};
use crate::voice::{RoomParticipant, VoiceService, finish_answered_call};

/// How often silent members are looked for; a timeout is honoured to within this much.
const AFK_SWEEP_INTERVAL: Duration = Duration::from_secs(15);

/// What a move toast calls the mover, since nobody moved the member by hand.
const AFK_MOVER_NAME: &str = "The AFK timeout";

pub(crate) fn spawn_afk_sweep(state: AppState) {
    let alarm = state.voice.afk().alarm().clone();
    let tracked = state.voice.clone();
    spawn_while_busy(
        AFK_SWEEP_INTERVAL,
        alarm,
        move || !tracked.afk().is_empty(),
        move || {
            let state = state.clone();
            async move { afk_pass_for(&state, Instant::now()).await }
        },
    );
}

/// [`afk_pass_at`] with the server's modules asked as well.
pub async fn afk_pass_for(state: &AppState, now: Instant) {
    let askers = Askers {
        store: &state.store,
        voice: &state.voice,
        modules: Some(state),
    };
    pass(askers, &state.hub, now).await;
}

/// One pass of the AFK sweep as of `now`.
pub async fn afk_pass_at(store: &Store, voice: &VoiceService, hub: &Hub, now: Instant) {
    let askers = Askers {
        store,
        voice,
        modules: None,
    };
    pass(askers, hub, now).await;
}

async fn pass(askers: Askers<'_>, hub: &Hub, now: Instant) {
    let Askers { store, voice, .. } = askers;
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
    let mut calls = Calls::new(voice);
    for (user, channel) in voice.afk().overdue_at(timeout, now) {
        match calls.silence(user, channel).await {
            Silence::Unknown => {}
            Silence::Excused => voice.afk().touch_at(user, channel, now),
            Silence::Gone => voice.afk().forget(user, channel),
            Silence::Idle => act(askers, hub, &mut calls, settings, user, channel).await,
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

/// Who is in which call, asked of the SFU once a pass for each call.
struct Calls<'a> {
    voice: &'a VoiceService,
    /// `None` for a call the SFU gave no answer about.
    listed: HashMap<ChannelId, Option<Vec<RoomParticipant>>>,
    /// Sent to the AFK channel in this pass, so the SFU does not list them there yet.
    sent: Vec<UserId>,
}

impl<'a> Calls<'a> {
    fn new(voice: &'a VoiceService) -> Self {
        Self {
            voice,
            listed: HashMap::new(),
            sent: Vec::new(),
        }
    }

    async fn list(&mut self, channel: ChannelId) -> Option<&[RoomParticipant]> {
        if !self.listed.contains_key(&channel) {
            let answer = self.voice.list_participants(channel).await.ok();
            self.listed.insert(channel, answer);
        }
        self.listed.get(&channel)?.as_deref()
    }

    async fn silence(&mut self, user: UserId, channel: ChannelId) -> Silence {
        let Some(list) = self.list(channel).await else {
            return Silence::Unknown;
        };
        match list.iter().find(|p| p.user_id == user) {
            None => Silence::Gone,
            Some(p) if p.is_sharing_screen || p.has_video => Silence::Excused,
            Some(_) => Silence::Idle,
        }
    }

    /// Everybody in the AFK channel, those on their way from this pass included.
    async fn in_afk_channel(&mut self, channel: ChannelId) -> Option<Vec<UserId>> {
        let listed = self.list(channel).await?;
        let mut people: Vec<UserId> = listed.iter().map(|p| p.user_id).collect();
        people.extend(&self.sent);
        Some(people)
    }
}

async fn act(
    askers: Askers<'_>,
    hub: &Hub,
    calls: &mut Calls<'_>,
    settings: AfkSettings,
    user: UserId,
    from: ChannelId,
) {
    let Askers { store, voice, .. } = askers;
    let destination = match settings.action {
        AfkAction::Move => move_destination(askers, calls, user, from).await,
        AfkAction::Disconnect => Destination::None,
    };
    let destination = match destination {
        Destination::Channel(id, name) => Some((id, name)),
        Destination::None => None,
        Destination::NoRoomNow => return,
    };
    // Tracking stays until the SFU lets them go, so the next pass tries again.
    let at = now_ms();
    if let Err(err) = voice.remove_from_room(from, user).await {
        tracing::warn!(?err, %from, "could not take an idle member out of their call");
        return;
    }
    if destination.is_none()
        && let Err(err) = store.remove_from_call(user, from, at).await
    {
        tracing::warn!(%err, "could not write down that an idle member is off their call");
    }
    voice.afk().forget(user, from);
    if voice.forget_heartbeat_reporting_removed(user, from) {
        hub.publish(Event::VoiceActivityChanged { channel_id: from });
    }
    let moved = destination.is_some();
    if moved {
        calls.sent.push(user);
    }
    if let Some((to, _)) = &destination
        && let Err(err) = store.move_call_choice(user, from, *to).await
    {
        tracing::warn!(%err, "could not carry an idle member's call to the afk channel");
    }
    match destination {
        Some((id, name)) => hub.publish(Event::VoiceMoved {
            user_id: user,
            from_channel_id: from,
            to_channel_id: id,
            to_channel_name: name,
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

/// Where a silent member goes.
enum Destination {
    Channel(ChannelId, String),
    /// There is no AFK channel for them, so their call ends.
    None,
    /// The AFK channel would turn them away now. They stay where they are and the next pass asks again.
    NoRoomNow,
}

/// [`ask_destination`], asked again when a module hook took its time: they may have left or
/// spoken meanwhile, and rights may have changed.
async fn move_destination(
    askers: Askers<'_>,
    calls: &mut Calls<'_>,
    user: UserId,
    from: ChannelId,
) -> Destination {
    let (destination, was_slow) = ask_destination(askers, calls, user, from).await;
    if !was_slow {
        return destination;
    }
    calls.listed.clear();
    if !matches!(calls.silence(user, from).await, Silence::Idle) {
        return Destination::NoRoomNow;
    }
    let askers = Askers {
        modules: None,
        ..askers
    };
    ask_destination(askers, calls, user, from).await.0
}

/// Where they would go now, and whether a module hook was asked on the way.
async fn ask_destination(
    askers: Askers<'_>,
    calls: &mut Calls<'_>,
    user: UserId,
    from: ChannelId,
) -> (Destination, bool) {
    let store = askers.store;
    let Ok(Some(to)) = store.afk_channel().await else {
        return (Destination::None, false);
    };
    if to.id == from {
        return (Destination::None, false);
    }
    let Ok(held) = store.permissions_in_channel(user, to.id).await else {
        return (Destination::None, false);
    };
    if !held.contains(Permissions::VIEW_CHANNEL.union(Permissions::CONNECT)) {
        return (Destination::None, false);
    }
    let coming = calls.sent.len();
    let Some(present) = calls.in_afk_channel(to.id).await else {
        return (Destination::NoRoomNow, false);
    };
    let sent = Sent {
        user,
        from,
        to: &to,
        coming,
    };
    match turned_away(askers, sent, &present).await {
        Ok(asked) if asked.why.is_none() => (Destination::Channel(to.id, to.name), asked.was_slow),
        Ok(_) => (Destination::NoRoomNow, false),
        // What went wrong was logged where it became an `ApiError`.
        Err(_) => {
            tracing::warn!(%from, "could not ask whether the afk channel has room");
            (Destination::NoRoomNow, false)
        }
    }
}
