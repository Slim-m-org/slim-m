// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use std::time::{Duration, Instant};

use super::*;
use crate::voice::{CARD_BYTES, SEALED_KEY_BYTES};

const LATER: Duration = Duration::from_secs(61);

struct World {
    calls: EncryptedCallRegistry,
    channel: ChannelId,
    call: Uuid,
    durable: tokio::sync::broadcast::Receiver<Event>,
    passing: tokio::sync::broadcast::Receiver<Event>,
    now: Instant,
}

impl World {
    fn start(mode: Mode) -> Self {
        let hub = Hub::new();
        let calls = EncryptedCallRegistry::new(EncryptedCalls::All);
        calls.announce_to(&hub);
        let (channel, now) = (ChannelId::generate(), Instant::now());
        let call = calls.begin(channel, mode, false, now).0.call_id;
        Self {
            calls,
            channel,
            call,
            durable: hub.subscribe(),
            passing: hub.subscribe_ephemeral(),
            now,
        }
    }

    fn joins(&self, user: UserId, mark: u8) -> Result<CallKeys, KeyRefusal> {
        self.calls
            .put_card(self.channel, self.call, card(user, mark), self.now)
    }

    fn sends(&self, user: UserId, mark: u8, number: u32, to: &[u8]) -> Result<(), KeyRefusal> {
        let boxes = to
            .iter()
            .map(|&to| ([to; 32], [mark; SEALED_KEY_BYTES]))
            .collect();
        self.calls
            .send_keys(self.channel, (user, &[mark; 32]), number, boxes)
    }

    fn kept_for(&self, user: UserId, mark: u8) -> CallKeys {
        self.calls
            .keys(self.channel, user, &[mark; 32], self.now)
            .unwrap()
    }
}

/// A card whose id is `mark` over and over.
fn card(user_id: UserId, mark: u8) -> VouchedCard {
    VouchedCard {
        user_id,
        id: [mark; 32],
        card: [mark; CARD_BYTES],
        vouch: [0; 64],
    }
}

fn card_news(world: &mut World) -> Arc<CallCardNews> {
    match world.durable.try_recv().unwrap() {
        Event::CallCard(news) => news,
        other => panic!("not about a card: {other:?}"),
    }
}

#[test]
fn a_newcomer_gets_the_newest_key_and_never_an_older_one() {
    let world = World::start(None);
    let (ann, ben) = (UserId::generate(), UserId::generate());
    world.joins(ann, 1).unwrap();
    world.joins(ben, 2).unwrap();
    world.sends(ann, 1, 1, &[2]).unwrap();
    assert_eq!(world.kept_for(ben, 2).sealed.len(), 1);

    world.sends(ann, 1, 2, &[]).unwrap();
    assert!(world.kept_for(ben, 2).sealed.is_empty());
    assert_eq!(world.sends(ann, 1, 1, &[2]), Err(KeyRefusal::OldNumber));
    world.sends(ann, 1, 2, &[2]).unwrap();
    assert_eq!(
        world.kept_for(ben, 2).sealed,
        vec![([1; 32], [1; SEALED_KEY_BYTES])]
    );
}

#[test]
fn a_new_card_takes_the_place_of_the_old_one_with_everything_sealed_for_it() {
    let mut world = World::start(None);
    let (ann, ben) = (UserId::generate(), UserId::generate());
    world.joins(ann, 1).unwrap();
    world.joins(ben, 2).unwrap();
    world.sends(ann, 1, 1, &[2]).unwrap();
    world.sends(ben, 2, 1, &[1]).unwrap();
    while world.durable.try_recv().is_ok() {}

    world.joins(ben, 3).unwrap();
    let news = card_news(&mut world);
    assert!(news.audience.contains(&ben), "his first device has to hear");
    assert!(
        matches!(&news.change, CardChange::Joined { replaces, .. } if *replaces == Some([2; 32]))
    );
    assert!(world.kept_for(ben, 3).sealed.is_empty());
    assert!(world.kept_for(ann, 1).sealed.is_empty());
    assert_eq!(world.sends(ben, 2, 2, &[1]), Err(KeyRefusal::Replaced));
    world.joins(ben, 3).unwrap();
    assert!(world.durable.try_recv().is_err(), "the same card again");
}

#[test]
fn the_fifty_first_person_finds_no_place_and_a_returning_one_does() {
    let world = World::start(None);
    let people: Vec<UserId> = (0..MAX_PEOPLE).map(|_| UserId::generate()).collect();
    for (at, &user) in people.iter().enumerate() {
        world.joins(user, at as u8).unwrap();
    }
    let one_more = UserId::generate();
    assert!(!world.calls.has_room(world.channel, one_more, 0));
    assert_eq!(world.joins(one_more, 200).unwrap_err(), KeyRefusal::Full);
    assert!(world.calls.has_room(world.channel, people[3], 0));
    world.joins(people[3], 201).unwrap();
}

#[test]
fn one_change_of_a_key_is_one_event_for_all_receivers() {
    let mut world = World::start(None);
    let ann = UserId::generate();
    world.joins(ann, 1).unwrap();
    for mark in 2..=50 {
        world.joins(UserId::generate(), mark).unwrap();
    }
    let to: Vec<u8> = (2..=60).collect();
    world.sends(ann, 1, 1, &to).unwrap();
    let Event::CallKeys(news) = world.passing.try_recv().unwrap() else {
        panic!("no keys");
    };
    assert!(matches!(&news.notice, KeyNotice::Sealed { boxes, .. } if boxes.len() == 49));
    assert!(world.passing.try_recv().is_err());
}

#[test]
fn somebody_who_left_is_named_to_the_others() {
    let mut world = World::start(None);
    let (ann, ben) = (UserId::generate(), UserId::generate());
    world.joins(ann, 1).unwrap();
    world.joins(ben, 2).unwrap();
    while world.durable.try_recv().is_ok() {}
    world.calls.leave(world.channel, ben, false);
    let news = card_news(&mut world);
    assert_eq!(news.audience, vec![ann]);
    assert!(matches!(news.change, CardChange::Left { user_id, .. } if user_id == ben));
    world.calls.leave(world.channel, ben, false);
    assert!(world.durable.try_recv().is_err());
}

#[test]
fn a_running_call_keeps_what_it_is_and_the_next_one_may_differ() {
    let world = World::start(None);
    let (calls, channel, now) = (&world.calls, world.channel, world.now);
    let normal = Some(NormalBecause::Space);
    let (first, is_new) = calls.begin(channel, normal, false, now);
    assert!(first.is_encrypted() && !is_new);
    assert!(calls.running(channel, true, now + LATER).is_some());
    assert!(calls.running(channel, false, now + LATER).is_none());

    let ann = UserId::generate();
    world.joins(ann, 1).unwrap();
    calls.leave(channel, ann, true);
    let (second, is_new) = calls.begin(channel, normal, false, now);
    assert!(is_new && second.mode == normal);
    assert_ne!(first.call_id, second.call_id);
    assert_eq!(world.joins(ann, 1).unwrap_err(), KeyRefusal::NoCall);
}

#[test]
fn tidying_gives_up_who_never_came_and_calls_nobody_is_in() {
    let world = World::start(None);
    let (ann, ben) = (UserId::generate(), UserId::generate());
    world.joins(ann, 1).unwrap();
    world.joins(ben, 2).unwrap();
    let calls = &world.calls;
    let soon = world.now + Duration::from_secs(59);
    assert!(calls.tidy(soon, |_, _| false, |_| false).is_empty());
    assert_eq!(world.kept_for(ann, 1).people.len(), 2);

    let later = world.now + LATER;
    assert!(
        calls
            .tidy(later, |user, _| user == ann, |_| true)
            .is_empty()
    );
    assert_eq!(world.kept_for(ann, 1).people.len(), 1);
    // The look above was a sign of life at `now` only.
    let ended = calls.tidy(later, |_, _| false, |_| false);
    assert_eq!(ended.len(), 1);
    assert!(calls.is_empty());
}

#[test]
fn after_a_restart_nobody_is_called_gone_for_a_minute() {
    let calls = EncryptedCallRegistry::new(EncryptedCalls::All);
    let (channel, now, ann) = (ChannelId::generate(), Instant::now(), UserId::generate());
    let call = RunningCall {
        channel_id: channel,
        call_id: random_call_id(),
        mode: None,
    };
    calls.resume(vec![call], now);
    assert_eq!(calls.running(channel, false, now), Some(call));
    let back = calls
        .put_card(channel, call.call_id, card(ann, 1), now)
        .unwrap();
    assert!(!back.is_complete);
    let later = calls.keys(channel, ann, &[1; 32], now + LATER).unwrap();
    assert!(later.is_complete);
}

#[test]
fn a_card_that_lost_its_place_never_gets_it_back() {
    let world = World::start(None);
    let ann = UserId::generate();
    world.joins(ann, 1).unwrap();
    world.joins(ann, 2).unwrap();
    assert_eq!(world.joins(ann, 1).unwrap_err(), KeyRefusal::Replaced);
    assert_eq!(world.kept_for(ann, 2).people.len(), 1);

    world.calls.leave(world.channel, ann, false);
    assert_eq!(world.joins(ann, 1).unwrap_err(), KeyRefusal::Replaced);
    assert_eq!(world.sends(ann, 1, 1, &[]), Err(KeyRefusal::Replaced));
    world.joins(ann, 2).unwrap();
}

#[test]
fn what_is_kept_is_handed_out_and_only_the_rest_is_asked_for() {
    let mut world = World::start(None);
    let (ann, ben, eve) = (UserId::generate(), UserId::generate(), UserId::generate());
    for (user, mark) in [(ann, 1), (ben, 2), (eve, 3)] {
        world.joins(user, mark).unwrap();
    }
    world.sends(ann, 1, 1, &[3]).unwrap();
    while world.passing.try_recv().is_ok() {}

    let wants = |cards: &[CardId]| {
        let mine = (eve, &[3; 32]);
        world.calls.want_keys(world.channel, mine, cards, world.now)
    };
    let kept = wants(&[[1; 32]]).unwrap();
    assert_eq!(kept.sealed, vec![([1; 32], [1; SEALED_KEY_BYTES])]);
    assert!(world.passing.try_recv().is_err(), "ann was not bothered");

    wants(&[[1; 32], [2; 32]]).unwrap();
    let Event::CallKeys(news) = world.passing.try_recv().unwrap() else {
        panic!("nobody was asked");
    };
    assert!(matches!(&news.notice, KeyNotice::Wanted { asked } if **asked == [ben]));
}

#[test]
fn a_card_signed_for_the_call_before_gets_no_place_in_the_next() {
    let world = World::start(None);
    world.calls.end(world.channel);
    world.calls.begin(world.channel, None, false, world.now);
    let refused = world.joins(UserId::generate(), 1);
    assert_eq!(refused.unwrap_err(), KeyRefusal::NoCall);
}
