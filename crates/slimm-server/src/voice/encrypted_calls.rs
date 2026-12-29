// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which running calls are encrypted, who holds a card in them, and the newest sealed keys
//! (docs/call-encryption.md, section 6). What a call is never changes while it runs.
//!
//! Cards and sealed keys live in memory only. News goes out under the lock, so that a card and
//! its going never pass each other.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use rand_core::RngCore as _;
use uuid::Uuid;

use super::call_card::{CardBytes, CardId, SealedKey};
use crate::config::EncryptedCalls;
use crate::hub::{CallCardNews, CallKeyNews, CardChange, Event, Hub, KeyNotice, SealedFor};
use crate::ids::{ChannelId, UserId};

/// How many people an encrypted call holds, managers included.
pub const MAX_PEOPLE: usize = 50;

/// How long a call counts as running, and a card as in use, with nobody seen in it: the time from
/// a token to the first sign of life, and from a restart until every app has called again.
pub const GRACE: Duration = Duration::from_secs(60);

/// How many earlier cards of one member a call remembers, far more than anybody has devices.
const REPLACED_KEPT: usize = 64;

/// Why a call is a normal one, as its people are told.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NormalBecause {
    /// The channel is set so.
    Channel,
    /// The Space forbids encrypted calls.
    Space,
    /// Whoever began it has an app that cannot encrypt.
    App,
    /// Whoever began it agreed to a call without.
    Agreed,
}

impl NormalBecause {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Channel => "channel",
            Self::Space => "space",
            Self::App => "app",
            Self::Agreed => "agreed",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        [Self::Channel, Self::Space, Self::App, Self::Agreed]
            .into_iter()
            .find(|reason| reason.as_str() == value)
    }
}

/// `None` is an encrypted call.
pub type Mode = Option<NormalBecause>;

/// One running call, as `running_calls` keeps it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RunningCall {
    pub channel_id: ChannelId,
    pub call_id: Uuid,
    pub mode: Mode,
}

impl RunningCall {
    pub fn is_encrypted(&self) -> bool {
        self.mode.is_none()
    }
}

/// A card the server has checked and vouched for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VouchedCard {
    pub user_id: UserId,
    pub id: CardId,
    pub card: CardBytes,
    pub vouch: [u8; 64],
}

/// Somebody in the call, and the number of the newest key they sent; 0 for none.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub card: Arc<VouchedCard>,
    pub number: u32,
}

/// What one app has to know about its call.
#[derive(Debug, Clone)]
pub struct CallKeys {
    pub call_id: Uuid,
    pub people: Vec<Person>,
    /// The kept keys for the one who asks, by the card of who sent them.
    pub sealed: Vec<(CardId, SealedKey)>,
    /// Whether `people` is everybody; not for the first minute after a restart.
    pub is_complete: bool,
}

/// Why the server takes no card or key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyRefusal {
    /// No encrypted call runs here.
    NoCall,
    Full,
    /// The call has no card of this member: the server is new, or they were given up.
    NoCard,
    /// The call has another card of this member, from a later app of theirs.
    Replaced,
    /// A newer key was sent already.
    OldNumber,
}

struct Holder {
    card: Arc<VouchedCard>,
    since: Instant,
    number: u32,
}

struct Call {
    call: RunningCall,
    /// When it last had somebody, or a token for it was asked for; `None` once everybody left.
    touched: Option<Instant>,
    /// Set for a call from before a restart, whose cards come back one by one.
    resumed: Option<Instant>,
    holders: HashMap<UserId, Holder>,
    /// By sender and receiver.
    sealed: HashMap<(UserId, UserId), SealedKey>,
    /// Cards whose place a later one of the same member took; none of them comes back.
    replaced: HashMap<UserId, VecDeque<CardId>>,
}

impl Call {
    fn new(call: RunningCall, now: Instant) -> Self {
        Self {
            call,
            touched: Some(now),
            resumed: None,
            holders: HashMap::new(),
            sealed: HashMap::new(),
            replaced: HashMap::new(),
        }
    }

    fn is_recent(&self, now: Instant) -> bool {
        self.touched
            .is_some_and(|at| now.saturating_duration_since(at) < GRACE)
    }

    fn drop_holder(&mut self, user: UserId) -> Option<Holder> {
        let gone = self.holders.remove(&user)?;
        self.sealed
            .retain(|(from, to), _| *from != user && *to != user);
        Some(gone)
    }

    fn remember_replaced(&mut self, user: UserId, card: CardId) {
        let cards = self.replaced.entry(user).or_default();
        if cards.len() == REPLACED_KEPT {
            cards.pop_front();
        }
        cards.push_back(card);
    }

    fn is_replaced(&self, user: UserId, card: &CardId) -> bool {
        self.replaced
            .get(&user)
            .is_some_and(|cards| cards.contains(card))
    }

    fn is_mine(&self, user: UserId, card: &CardId) -> bool {
        self.check_card(user, card).is_ok()
    }

    fn check_card(&self, user: UserId, card: &CardId) -> Result<(), KeyRefusal> {
        match self.holders.get(&user) {
            Some(holder) if holder.card.id == *card => Ok(()),
            Some(_) => Err(KeyRefusal::Replaced),
            None if self.is_replaced(user, card) => Err(KeyRefusal::Replaced),
            None => Err(KeyRefusal::NoCard),
        }
    }

    fn keys_for(&self, user: UserId, now: Instant) -> CallKeys {
        let kept = |from: &UserId| self.sealed.get(&(*from, user)).copied();
        CallKeys {
            call_id: self.call.call_id,
            people: self
                .holders
                .values()
                .map(|h| Person {
                    card: h.card.clone(),
                    number: h.number,
                })
                .collect(),
            sealed: self
                .holders
                .iter()
                .filter_map(|(from, h)| Some((h.card.id, kept(from)?)))
                .collect(),
            is_complete: self
                .resumed
                .is_none_or(|at| now.saturating_duration_since(at) >= GRACE),
        }
    }
}

#[derive(Clone, Default)]
pub struct EncryptedCallRegistry {
    level: EncryptedCalls,
    calls: Arc<Mutex<HashMap<ChannelId, Call>>>,
    hub: Arc<OnceLock<Hub>>,
}

impl EncryptedCallRegistry {
    pub fn new(level: EncryptedCalls) -> Self {
        Self {
            level,
            ..Self::default()
        }
    }

    /// How far the operator has switched encrypted calls on.
    pub fn level(&self) -> EncryptedCalls {
        self.level
    }

    /// Where news goes. The first hub stays, since a server has one.
    pub(crate) fn announce_to(&self, hub: &Hub) {
        let _ = self.hub.set(hub.clone());
    }

    /// Takes up the calls from before a restart.
    pub fn resume(&self, calls: Vec<RunningCall>, now: Instant) {
        let mut state = self.lock();
        for call in calls {
            state.entry(call.channel_id).or_insert_with(|| Call {
                resumed: Some(now),
                ..Call::new(call, now)
            });
        }
    }

    pub fn is_empty(&self) -> bool {
        self.lock().is_empty()
    }

    /// The call running in `channel`, if any; `is_live` says whether somebody is in it.
    pub fn running(&self, channel: ChannelId, is_live: bool, now: Instant) -> Option<RunningCall> {
        let state = self.lock();
        let call = state.get(&channel)?;
        (is_live || call.is_recent(now)).then_some(call.call)
    }

    /// The running call, or a new one of `mode`; the flag says whether it is new.
    pub fn begin(
        &self,
        channel: ChannelId,
        mode: Mode,
        is_live: bool,
        now: Instant,
    ) -> (RunningCall, bool) {
        let mut state = self.lock();
        if let Some(call) = state.get_mut(&channel)
            && (is_live || call.is_recent(now))
        {
            call.touched = Some(now);
            return (call.call, false);
        }
        let call = RunningCall {
            channel_id: channel,
            call_id: random_call_id(),
            mode,
        };
        state.insert(channel, Call::new(call, now));
        (call, true)
    }

    /// Ends the call at once, for a channel that is gone or a call that could not be written down.
    pub fn end(&self, channel: ChannelId) {
        self.lock().remove(&channel);
    }

    /// Whether another person has a place in the call, with `coming` others on their way to it.
    pub fn has_room(&self, channel: ChannelId, user: UserId, coming: usize) -> bool {
        self.lock().get(&channel).is_none_or(|call| {
            call.holders.contains_key(&user) || call.holders.len() + coming < MAX_PEOPLE
        })
    }

    /// Whether a later card of `user` took the place of `card` in the running call.
    pub fn is_replaced(&self, channel: ChannelId, user: UserId, card: &CardId) -> bool {
        self.lock()
            .get(&channel)
            .is_some_and(|call| call.check_card(user, card) == Err(KeyRefusal::Replaced))
    }

    /// Gives `card`, made for the call `made_for`, its owner's place, in the stead of an earlier
    /// card of theirs. A card that lost its place that way does not get it back.
    pub fn put_card(
        &self,
        channel: ChannelId,
        made_for: Uuid,
        card: VouchedCard,
        now: Instant,
    ) -> Result<CallKeys, KeyRefusal> {
        let mut state = self.lock();
        let call = encrypted(&mut state, channel)?;
        // The call may have ended and another begun while the card was checked and signed.
        if call.call.call_id != made_for {
            return Err(KeyRefusal::NoCall);
        }
        let user = card.user_id;
        if call.is_mine(user, &card.id) {
            return Ok(call.keys_for(user, now));
        }
        if call.is_replaced(user, &card.id) {
            return Err(KeyRefusal::Replaced);
        }
        let replaces = call.drop_holder(user).map(|old| old.card.id);
        if let Some(old) = replaces {
            call.remember_replaced(user, old);
        }
        if call.holders.len() >= MAX_PEOPLE {
            return Err(KeyRefusal::Full);
        }
        call.touched = Some(now);
        let card = Arc::new(card);
        call.holders.insert(
            user,
            Holder {
                card: card.clone(),
                since: now,
                number: 0,
            },
        );
        self.tell(call, CardChange::Joined { card, replaces });
        Ok(call.keys_for(user, now))
    }

    pub fn keys(
        &self,
        channel: ChannelId,
        user: UserId,
        card: &CardId,
        now: Instant,
    ) -> Result<CallKeys, KeyRefusal> {
        let mut state = self.lock();
        let call = encrypted(&mut state, channel)?;
        call.check_card(user, card)?;
        call.touched = Some(now);
        Ok(call.keys_for(user, now))
    }

    /// Passes on and keeps `boxes`, one for each receiver's card. A card that is gone by now is
    /// left out, since its owner left while the message was on its way.
    pub fn send_keys(
        &self,
        channel: ChannelId,
        (user, card): (UserId, &CardId),
        number: u32,
        boxes: Vec<(CardId, SealedKey)>,
    ) -> Result<(), KeyRefusal> {
        let mut state = self.lock();
        let call = encrypted(&mut state, channel)?;
        call.check_card(user, card)?;
        let holder = call.holders.get_mut(&user).ok_or(KeyRefusal::NoCard)?;
        if number < holder.number {
            return Err(KeyRefusal::OldNumber);
        }
        if number > holder.number {
            holder.number = number;
            call.sealed.retain(|(from, _), _| *from != user);
        }
        let owners: HashMap<CardId, UserId> = call
            .holders
            .iter()
            .filter(|(owner, _)| **owner != user)
            .map(|(owner, h)| (h.card.id, *owner))
            .collect();
        let mut passed_on = Vec::with_capacity(boxes.len());
        for (to_card, sealed) in boxes {
            if let Some(&to) = owners.get(&to_card) {
                call.sealed.insert((user, to), sealed);
                passed_on.push(SealedFor {
                    to,
                    to_card,
                    sealed,
                });
            }
        }
        self.publish(Event::CallKeys(Arc::new(CallKeyNews {
            channel_id: channel,
            call_id: call.call.call_id,
            from_card: *card,
            notice: KeyNotice::Sealed {
                number,
                boxes: passed_on,
            },
        })));
        Ok(())
    }

    /// Hands `user` what is kept for them, and asks those of `cards` whose key is not kept to
    /// send it again, so that nobody can be made to send what the server still has.
    pub fn want_keys(
        &self,
        channel: ChannelId,
        (user, card): (UserId, &CardId),
        cards: &[CardId],
        now: Instant,
    ) -> Result<CallKeys, KeyRefusal> {
        let mut state = self.lock();
        let call = encrypted(&mut state, channel)?;
        call.check_card(user, card)?;
        let asked: Arc<[UserId]> = call
            .holders
            .iter()
            .filter(|(owner, h)| **owner != user && cards.contains(&h.card.id))
            .filter(|(owner, _)| !call.sealed.contains_key(&(**owner, user)))
            .map(|(owner, _)| *owner)
            .collect();
        if !asked.is_empty() {
            self.publish(Event::CallKeys(Arc::new(CallKeyNews {
                channel_id: channel,
                call_id: call.call.call_id,
                from_card: *card,
                notice: KeyNotice::Wanted { asked },
            })));
        }
        Ok(call.keys_for(user, now))
    }

    /// Takes back the card of somebody who left, was removed or was given up. With `is_empty`
    /// nobody else is there and the call is over, so the next one can be another kind at once.
    pub fn leave(&self, channel: ChannelId, user: UserId, is_empty: bool) {
        let mut state = self.lock();
        if let Some(call) = state.get_mut(&channel) {
            self.dismiss(call, user);
            if is_empty && call.holders.is_empty() {
                call.touched = None;
            }
        }
    }

    /// Tells the people in the call that `user` wants in with an app that cannot encrypt.
    pub fn tell_kept_out(&self, channel: ChannelId, user: UserId) {
        let state = self.lock();
        if let Some(call) = state.get(&channel) {
            self.tell(call, CardChange::KeptOut { user_id: user });
        }
    }

    /// Takes back the cards of people who never came, and forgets calls nobody is in any more.
    /// `is_there` answers for one person in a call, `is_live` for the call as a whole.
    pub fn tidy(
        &self,
        now: Instant,
        is_there: impl Fn(UserId, ChannelId) -> bool,
        is_live: impl Fn(ChannelId) -> bool,
    ) -> Vec<RunningCall> {
        let mut state = self.lock();
        let mut ended = Vec::new();
        for (&channel, call) in state.iter_mut() {
            let absent: Vec<UserId> = call
                .holders
                .iter()
                .filter(|(_, h)| now.saturating_duration_since(h.since) >= GRACE)
                .map(|(user, _)| *user)
                .filter(|user| !is_there(*user, channel))
                .collect();
            for user in absent {
                self.dismiss(call, user);
            }
            if is_live(channel) {
                call.touched = Some(now);
            } else if !call.is_recent(now) {
                ended.push(call.call);
            }
        }
        for call in &ended {
            state.remove(&call.channel_id);
        }
        ended
    }

    fn dismiss(&self, call: &mut Call, user: UserId) {
        if let Some(gone) = call.drop_holder(user) {
            self.tell(
                call,
                CardChange::Left {
                    user_id: user,
                    card_id: gone.card.id,
                },
            );
        }
    }

    fn tell(&self, call: &Call, change: CardChange) {
        self.publish(Event::CallCard(Arc::new(CallCardNews {
            channel_id: call.call.channel_id,
            call_id: call.call.call_id,
            audience: call.holders.keys().copied().collect(),
            change,
        })));
    }

    fn publish(&self, event: Event) {
        if let Some(hub) = self.hub.get() {
            hub.publish(event);
        }
    }

    fn lock(&self) -> MutexGuard<'_, HashMap<ChannelId, Call>> {
        self.calls
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
}

fn random_call_id() -> Uuid {
    let mut bytes = [0u8; 16];
    rand_core::OsRng.fill_bytes(&mut bytes);
    uuid::Builder::from_random_bytes(bytes).into_uuid()
}

fn encrypted(
    state: &mut HashMap<ChannelId, Call>,
    channel: ChannelId,
) -> Result<&mut Call, KeyRefusal> {
    state
        .get_mut(&channel)
        .filter(|call| call.call.is_encrypted())
        .ok_or(KeyRefusal::NoCall)
}

#[cfg(test)]
mod tests;
