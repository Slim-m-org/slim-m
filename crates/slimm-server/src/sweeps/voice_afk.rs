// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK timeout sweep: members of a call who have not spoken for the space's timeout are
//! moved to its AFK channel or disconnected, as the admin chose.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use super::spawn_while_busy;
use crate::hub::{Event, Hub, VoiceRemovalReason};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{AfkAction, AfkSettings, Channel, Store};
use crate::voice::encrypted_join::{Newcomer, kept_out, wanted};
use crate::voice::join_rules::Terms;
use crate::voice::{RoomParticipant, VoiceService, finish_answered_call};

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
    let mut calls = Calls::new(voice);
    for (user, channel) in voice.afk().overdue_at(timeout, now) {
        match calls.silence(user, channel).await {
            Silence::Unknown => {}
            Silence::Excused => voice.afk().touch_at(user, channel, now),
            Silence::Gone => voice.afk().forget(user, channel),
            Silence::Idle => act(store, hub, &mut calls, settings, user, channel).await,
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
    store: &Store,
    hub: &Hub,
    calls: &mut Calls<'_>,
    settings: AfkSettings,
    user: UserId,
    from: ChannelId,
) {
    let voice = calls.voice;
    let destination = match settings.action {
        AfkAction::Move => move_destination(store, calls, user, from).await,
        AfkAction::Disconnect => Destination::None,
    };
    let destination = match destination {
        Destination::Channel(id, name) => Some((id, name)),
        Destination::None => None,
        Destination::NoRoomNow => return,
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
    if moved {
        calls.sent.push(user);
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

async fn move_destination(
    store: &Store,
    calls: &mut Calls<'_>,
    user: UserId,
    from: ChannelId,
) -> Destination {
    let Ok(Some(to)) = store.afk_channel().await else {
        return Destination::None;
    };
    if to.id == from {
        return Destination::None;
    }
    let Ok(held) = store.permissions_in_channel(user, to.id).await else {
        return Destination::None;
    };
    if !held.contains(Permissions::VIEW_CHANNEL.union(Permissions::CONNECT)) {
        return Destination::None;
    }
    match has_place(store, calls, &to, (user, from)).await {
        Ok(true) => Destination::Channel(to.id, to.name),
        Ok(false) => Destination::NoRoomNow,
        Err(err) => {
            tracing::warn!(?err, %from, "could not ask whether the afk channel has room");
            Destination::NoRoomNow
        }
    }
}

/// Whether the AFK channel `to` would let `user` in now.
async fn has_place(
    store: &Store,
    calls: &mut Calls<'_>,
    to: &Channel,
    (user, from): (UserId, ChannelId),
) -> anyhow::Result<bool> {
    if is_kept_out(store, calls, to, (user, from)).await? {
        return Ok(false);
    }
    let Some(terms) = Terms::of(store, calls.voice, to, user).await? else {
        return Ok(true);
    };
    let present = calls.in_afk_channel(to.id).await;
    Ok(present.is_some_and(|present| terms.refuse(user, &present).is_none()))
}

/// Whether the call in the AFK channel is, or would begin as, an encrypted one that `user` cannot
/// take part in. An app nothing is known of counts as one that cannot encrypt.
async fn is_kept_out(
    store: &Store,
    calls: &Calls<'_>,
    to: &Channel,
    (user, from): (UserId, ChannelId),
) -> anyhow::Result<bool> {
    let voice = calls.voice;
    let mode = match voice.running_call(to.id) {
        Some(call) => call.mode,
        None => wanted(store, voice, to).await?,
    };
    if mode.is_some() {
        return Ok(false);
    }
    let who = Newcomer {
        user_id: user,
        is_bot: store.is_bot(user).await?,
        can_encrypt: voice.is_known_to_encrypt(user, from),
    };
    Ok(kept_out(voice, to.id, mode, who, calls.sent.len()).is_some())
}
