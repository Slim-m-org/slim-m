// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The background half of [`super::PushSender::notify_message`]: resolves
//! recipients, applies the per-recipient debounce, seals an envelope per
//! target, and calls the relay.
//!
//! Split out of `push.rs` to keep that file under the file-budget hard
//! ceiling rather than for any reason about what belongs where; every item
//! here is still `push`-private and reachable only through `super::`.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use crate::arrange::Arrange as _;
use crate::ids::{ChannelId, DeviceId, MessageId, UserId};
use crate::sleep::work;
use crate::store::{PushTarget, Store, now_ms};

use super::attention::{SkipReason, SkipSummary, narrow_with_reasons};
use super::debounce::{Asking, Covering, Debounce, Opened, Trigger};
use super::new_contacts::{self, Closing, Held, NewContacts, Telling};
use super::outbox::{Outbox, Outcome};
use super::read_clear::ReadClearGate;
use super::resend::{self, Resend};
use super::{Enabled, SentMessage, compose};

/// How long a device's `foreground` report counts as still current, the same
/// window a websocket viewing report gets. Past this
/// the app could have backgrounded or been killed without a fresh report (the
/// process was simply suspended, for instance), so treat the state as stale
/// and push anyway rather than risk a silent notification gap.
const FOREGROUND_FRESHNESS_MS: i64 = crate::viewing::FOREGROUND_FRESHNESS.as_millis() as i64;

/// What every push of this process shares.
type Gates = (
    Arc<Debounce>,
    Arc<ReadClearGate>,
    Arc<Outbox>,
    Arc<NewContacts>,
);

/// What a try knows from the one before it; nothing for the first.
#[derive(Default)]
pub(super) struct Again {
    /// The devices still to be woken, and which place each has among them.
    pub(super) only: Option<HashMap<DeviceId, usize>>,
    /// Who was connected when the message was written.
    pub(super) here: Option<HashSet<UserId>>,
}

/// Every error path logs and returns rather than propagating: there is no
/// caller left to report to, only the process log. What the relay or the database could not do
/// now is the outcome's to say, and [`super::outbox`] tries it again.
///
/// The recipient rule lives in [`super::message_recipients`], including why the author
/// and anybody who blocked them are dropped.
///
/// The debounce is decided once per device, so neither a second device nor a
/// second person is mistaken for a second burst trigger and dropped. A
/// recipient filtered out for being foreground never reaches that decision, so
/// their state can never cost a different recipient (or their own next genuine
/// message) a wake; see the module docs and [`Debounce`].
///
/// A window only stays shut when the device really took the push. Everything
/// else releases it: a batch that failed at the transport level, a device
/// whose push failed to seal (most likely a corrupt stored key), and the relay's
/// forbidden, rejected, retry, error and not_attempted statuses. Treating any of those as
/// success would suppress that device's next genuine message, turning a
/// dropped wake into a silently missing notification. For the same reason a
/// message covered by a window waits for how that push ends before it counts as settled.
///
/// A status this server does not recognize means the two repos have drifted on
/// the status vocabulary. It is handled as any other inactionable status rather
/// than crashing or misrouting, but logged, since it should never happen
/// against a relay built from the documented contract.
pub(super) async fn deliver(
    enabled: Arc<Enabled>,
    gates: Gates,
    store: Store,
    sent: SentMessage,
    again: Again,
) -> Outcome {
    let channel_id = sent.channel_id;
    let mut skips = SkipSummary::default();
    let mut tellings = Vec::new();
    let notes = (&mut skips, &mut tellings);
    let outcome = deliver_inner(enabled, gates, store.clone(), (sent, again), notes).await;
    log_skips(&store, channel_id, &skips).await;
    outcome.held_until(tellings)
}

/// One info line of counts per push event in a channel, so "no notification" is diagnosable from
/// the log; who was left out stays at debug, and a DM gets no info line at all.
async fn log_skips(store: &Store, channel_id: ChannelId, skips: &SkipSummary) {
    if skips.is_empty() {
        return;
    }
    let users: Vec<String> = skips.users.iter().map(ToString::to_string).collect();
    let foreground: Vec<String> = skips
        .foreground_reports
        .iter()
        .map(|(device, age_ms)| format!("{device}:{}ms", age_ms.unwrap_or(-1)))
        .collect();
    tracing::debug!(
        %channel_id, users = %users.join(","), foreground = %foreground.join(","),
        devices = %skips.signal_devices.join(","),
        "push: recipients skipped, by id"
    );
    let is_dm = store
        .channel(channel_id)
        .await
        .ok()
        .flatten()
        .is_none_or(|channel| channel.kind == "dm");
    if !is_dm {
        tracing::info!(%channel_id, %skips, "push: recipients skipped");
    }
}

fn log_skip_detail(channel_id: ChannelId, user_id: UserId, reasons: &[SkipReason]) {
    tracing::debug!(%channel_id, %user_id, ?reasons, "push: recipient skipped");
}

async fn deliver_inner(
    enabled: Arc<Enabled>,
    (debounce, read_clear, outbox, contacts): Gates,
    store: Store,
    (sent, again): (SentMessage, Again),
    (skips, tellings): (&mut SkipSummary, &mut Vec<Telling>),
) -> Outcome {
    let (channel_id, message_id) = (sent.channel_id, sent.message_id);
    let (recipients, mentioned) = match compose::audience(&store, &sent, again.here.clone()).await {
        Ok(audience) => audience,
        Err(err) => {
            tracing::warn!(error = %err, %channel_id, "push: failed to resolve recipients");
            return Outcome::NOT_TRIED;
        }
    };
    let narrowed = match narrow_with_reasons(
        &store,
        channel_id,
        sent.seq,
        &sent.presence.viewing(),
        recipients,
    )
    .await
    {
        Ok(narrowed) => narrowed,
        Err(err) => {
            tracing::warn!(error = %err, %channel_id, "push: failed to read attention state");
            return Outcome::NOT_TRIED;
        }
    };
    for (user_id, reasons) in &narrowed.skipped {
        skips.note(*user_id, reasons);
        log_skip_detail(channel_id, *user_id, reasons);
    }
    let recipients = narrowed.kept;
    if recipients.is_empty() {
        return Outcome::Settled;
    }

    let mut targets = match store.push_targets(&recipients).await {
        Ok(targets) => targets,
        Err(err) => {
            tracing::warn!(error = %err, %channel_id, "push: failed to load push targets");
            return Outcome::NOT_TRIED;
        }
    };

    if let Some(only) = &again.only {
        targets.retain(|target| only.contains_key(&target.device_id));
        targets.arrange_by_key(|target| only[&target.device_id]);
    }

    let now = now_ms();
    let (foreground, mut targets): (Vec<_>, Vec<_>) = targets
        .into_iter()
        .partition(|target| is_foreground_and_recent(target, now));
    let still_targeted: HashSet<UserId> = targets.iter().map(|t| t.user_id).collect();
    let mut silenced = HashSet::new();
    for target in &foreground {
        if still_targeted.contains(&target.user_id) || !silenced.insert(target.user_id) {
            continue;
        }
        let age_ms = target.lifecycle_reported_at.map(|at| now - at);
        skips.note_foreground_device(target.user_id, target.device_id, age_ms);
    }
    let flood = Flood {
        enabled: &enabled,
        contacts: &contacts,
        outbox: &outbox,
        store: &store,
        sent: &sent,
    };
    *tellings = flood.hold_back(&mut targets, &mentioned).await;
    if targets.is_empty() {
        return Outcome::Settled;
    }

    let mut opened: HashMap<DeviceId, Opened> = HashMap::new();
    let mut covered: Vec<(UserId, DeviceId, Covering)> = Vec::new();
    for target in &targets {
        let (user_id, device_id) = (target.user_id, target.device_id);
        let asking = Asking {
            message_id,
            is_mention: mentioned.contains(&user_id),
        };
        match debounce.trigger(channel_id, device_id, asking) {
            Trigger::Fires(window) => drop(opened.insert(device_id, window)),
            Trigger::Covered(by) => covered.push((user_id, device_id, by)),
        }
    }
    targets.retain(|target| opened.contains_key(&target.device_id));
    let fired: HashSet<UserId> = targets.iter().map(|t| t.user_id).collect();
    let covered_people: HashSet<UserId> = covered.iter().map(|(user_id, ..)| *user_id).collect();
    for &user_id in covered_people.difference(&fired) {
        skips.note_debounced(user_id);
    }
    if targets.is_empty() {
        return Outcome::of(left_by_others(message_id, covered).await, true);
    }

    let messages = compose::sealed(&store, &sent, &mut targets, &mentioned).await;

    let mut release = |device_id: DeviceId| {
        if let Some(window) = opened.remove(&device_id) {
            debounce.release(channel_id, device_id, window);
        }
    };
    // Nothing sealed means nothing was attempted, so release; see this function's own doc.
    let sealed: HashSet<DeviceId> = messages.iter().map(|m| m.device_id).collect();
    for target in &targets {
        if !sealed.contains(&target.device_id) {
            release(target.device_id);
        }
    }
    if messages.is_empty() {
        return Outcome::of(left_by_others(message_id, covered).await, true);
    }

    for user_id in messages.iter().map(|m| m.user_id).collect::<HashSet<_>>() {
        read_clear.notified(user_id, channel_id);
    }

    // Only a Delivered device counts as a wake; see this function's doc.
    let resend = Resend {
        store: &store,
        sent: &sent,
        here: again.here,
        outbox: &outbox,
    };
    let sent = resend::send(&enabled, messages, &resend).await;
    // It can land after a read push went out; re-arm so the next read takes it down.
    for &user_id in &sent.delivered {
        read_clear.notified(user_id, channel_id);
    }
    for (device_id, window) in opened {
        let was_delivered = sent.reached.contains(&device_id);
        tracing::debug!(%message_id, %device_id, was_delivered, "push: sent");
        match was_delivered {
            true => Debounce::delivered(window),
            false => debounce.release(channel_id, device_id, window),
        }
    }
    let mut waiting = sent.waiting;
    waiting.extend(left_by_others(message_id, covered).await);
    Outcome::of(waiting, sent.was_answered)
}

/// What decides whether a push waits for a summary; see [`new_contacts`].
struct Flood<'a> {
    enabled: &'a Arc<Enabled>,
    contacts: &'a Arc<NewContacts>,
    outbox: &'a Arc<Outbox>,
    store: &'a Store,
    sent: &'a SentMessage,
}

impl Flood<'_> {
    /// Takes out of `targets` the devices that hear of this new conversation in their summary, and
    /// answers the summaries to wait for. A mention is never held, and a failed lookup pushes as usual.
    async fn hold_back(
        &self,
        targets: &mut Vec<PushTarget>,
        mentioned: &HashSet<UserId>,
    ) -> Vec<Telling> {
        let mut tellings = Vec::new();
        let channel_id = self.sent.channel_id;
        // Asked once here, so a message in a server channel costs no query per recipient.
        let channel = self.store.channel(channel_id).await;
        if !matches!(channel, Ok(Some(channel)) if channel.kind == "dm") {
            return tellings;
        }
        let mut first: HashMap<UserId, bool> = HashMap::new();
        let mut kept = Vec::with_capacity(targets.len());
        for target in targets.drain(..) {
            let user_id = target.user_id;
            if mentioned.contains(&user_id) {
                kept.push(target);
                continue;
            }
            let is_first = match first.get(&user_id) {
                Some(&is_first) => is_first,
                None => {
                    let author_id = self.sent.author_id;
                    let found = self.store.is_first_contact(channel_id, author_id, user_id);
                    let is_first = found.await.unwrap_or_else(|err| {
                        tracing::warn!(error = %err, "push: could not tell whether a sender is new");
                        false
                    });
                    *first.entry(user_id).or_insert(is_first)
                }
            };
            if !is_first || !self.is_held(&target, &mut tellings) {
                kept.push(target);
            }
        }
        *targets = kept;
        tellings
    }

    fn is_held(&self, target: &PushTarget, tellings: &mut Vec<Telling>) -> bool {
        let held = Held {
            author_id: self.sent.author_id,
            message_id: self.sent.message_id,
            seq: self.sent.seq,
        };
        let place = self
            .contacts
            .place(target.device_id, self.sent.channel_id, held);
        if place.opened {
            let closing = new_contacts::close(Closing {
                enabled: self.enabled.clone(),
                contacts: self.contacts.clone(),
                outbox: self.outbox.clone(),
                store: self.store.clone(),
                presence: self.sent.presence.clone(),
                user_id: target.user_id,
                device_id: target.device_id,
            });
            work::spawn("pushes", closing);
        }
        tellings.extend(place.telling);
        place.is_held
    }
}

/// The devices whose push for the whole burst did not get through after all.
async fn left_by_others(
    message_id: MessageId,
    covered: Vec<(UserId, DeviceId, Covering)>,
) -> Vec<DeviceId> {
    let mut left = Vec::new();
    for (_, device_id, by) in covered {
        let covered_by = by.by;
        let was_delivered = by.was_delivered().await;
        tracing::debug!(%message_id, %device_id, %covered_by, was_delivered, "push: covered");
        if !was_delivered {
            left.push(device_id);
        }
    }
    left
}

/// True if a device's most recent lifecycle report says foreground and that
/// report is still fresh. WebSocket presence is deliberately not consulted
/// here: iOS suspends a socket without closing it, so a connected socket is
/// not evidence the app can show anything right now.
///
/// `pub(super)` rather than private: `call_ring.rs`'s own ring push shares
/// this exact check, for the same reason - a foreground app already has the
/// live ring event, so a push would only duplicate what it just showed.
pub(super) fn is_foreground_and_recent(target: &crate::store::PushTarget, now: i64) -> bool {
    let Some(state) = target.lifecycle_state.as_deref() else {
        return false;
    };
    let Some(reported_at) = target.lifecycle_reported_at else {
        return false;
    };
    crate::viewing::is_foreground_label(state) && now - reported_at < FOREGROUND_FRESHNESS_MS
}

#[cfg(test)]
mod tests {
    use super::{FOREGROUND_FRESHNESS_MS, is_foreground_and_recent};
    use crate::ids::{DeviceId, UserId};
    use crate::store::PushTarget;

    fn target(state: Option<&str>, reported_at: Option<i64>) -> PushTarget {
        PushTarget {
            user_id: UserId::generate(),
            device_id: DeviceId::generate(),
            platform: "ios".to_owned(),
            push_token: "t".to_owned(),
            voip_push_token: None,
            push_public_key: Vec::new(),
            lifecycle_state: state.map(str::to_owned),
            lifecycle_reported_at: reported_at,
            include_content: false,
        }
    }

    /// A device that reported itself foreground within the freshness window is
    /// suppressed; one whose report has aged past the window is not, since it
    /// may well be backgrounded by now.
    #[test]
    fn freshness_is_a_half_open_window() {
        let base = 1_000_000;
        let fresh = target(Some("foreground"), Some(base));
        assert!(is_foreground_and_recent(
            &fresh,
            base + FOREGROUND_FRESHNESS_MS - 1
        ));
        // Exactly at the window is already stale: the bound is strict.
        assert!(!is_foreground_and_recent(
            &fresh,
            base + FOREGROUND_FRESHNESS_MS
        ));
    }

    #[test]
    fn only_the_foreground_state_suppresses() {
        let now = 1_000_000;
        assert!(!is_foreground_and_recent(
            &target(Some("background"), Some(now)),
            now
        ));
    }

    /// Missing lifecycle data defaults to *not* suppressing, so an absent or
    /// never-reported state can never silence a push that should fire.
    #[test]
    fn missing_lifecycle_data_never_suppresses() {
        let now = 1_000_000;
        assert!(!is_foreground_and_recent(&target(None, Some(now)), now));
        assert!(!is_foreground_and_recent(
            &target(Some("foreground"), None),
            now
        ));
    }
}
