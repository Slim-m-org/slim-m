// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whose messages wait to be deleted. Everybody has one place, however often they are removed.

use std::collections::HashMap;
use std::collections::hash_map::Entry;
use std::sync::{LazyLock, Mutex, MutexGuard, PoisonError};

use axum::http::StatusCode;

use super::super::super::error::ApiError;
use crate::ids::UserId;
use crate::store::now_ms;

const MOST: usize = 256;
/// The largest bulk ban of a Discord library.
const MOST_OF_ONE: usize = 200;
const COME_BACK_SECONDS: i64 = 30;

/// What is still to be deleted of one member.
#[derive(Clone, Copy)]
pub(super) struct Job {
    /// Who asked last. It ends when they could not ask any more.
    pub(super) moderator: UserId,
    /// Taken before the removal was written, so that nothing after it is older.
    pub(super) removed_at: i64,
    /// From when to when the messages were written. The end keeps what somebody writes who has
    /// come back in the meantime.
    pub(super) window: (i64, i64),
    /// How many go at most.
    pub(super) left: i64,
    /// Goes up when another request changes it.
    version: u32,
}

impl Job {
    pub(super) fn new(
        (moderator, removed_at): (UserId, i64),
        window: (i64, i64),
        left: i64,
    ) -> Self {
        Self {
            moderator,
            removed_at,
            window,
            left,
            version: 0,
        }
    }
}

struct Place {
    /// In whose share it is.
    by: UserId,
    /// Requests that may still need it.
    requests: usize,
    job: Option<Job>,
}

static PLACES: LazyLock<Mutex<HashMap<UserId, Place>>> = LazyLock::new(Mutex::default);

fn places() -> MutexGuard<'static, HashMap<UserId, Place>> {
    PLACES.lock().unwrap_or_else(PoisonError::into_inner)
}

fn leave(places: &mut HashMap<UserId, Place>, target: UserId) {
    if let Entry::Occupied(place) = places.entry(target)
        && place.get().requests == 0
        && place.get().job.is_none()
    {
        place.remove();
    }
}

/// A place for each member of one request. Asked for before any of them is removed, so that a
/// refusal leaves everything as it was.
pub(in crate::http::members) struct Booked {
    targets: Vec<UserId>,
    pub(super) at: i64,
}

impl Booked {
    pub(in crate::http::members) fn new(
        moderator: UserId,
        targets: &[UserId],
    ) -> Result<Self, ApiError> {
        let mut places = places();
        let new = targets.iter().filter(|who| !places.contains_key(who));
        let new = new.count();
        let of_one = places.values().filter(|place| place.by == moderator);
        if places.len() + new > MOST || (new > 0 && of_one.count() + new > MOST_OF_ONE) {
            return Err(ApiError::Later {
                status: StatusCode::TOO_MANY_REQUESTS,
                message: "messages of many removed members are still being deleted; try again later, or remove them without deleting messages",
                code: "message_deletion_busy",
                retry_after_seconds: COME_BACK_SECONDS,
            });
        }
        for target in targets {
            let place = places.entry(*target).or_insert(Place {
                by: moderator,
                requests: 0,
                job: None,
            });
            place.requests += 1;
        }
        Ok(Self {
            targets: targets.to_vec(),
            at: now_ms(),
        })
    }
}

impl Drop for Booked {
    fn drop(&mut self) {
        let mut places = places();
        for target in &self.targets {
            if let Some(place) = places.get_mut(target) {
                place.requests -= 1;
            }
            leave(&mut places, *target);
        }
    }
}

/// Holds every place, so a test can meet a full list without removing hundreds; `None` while
/// somebody has one.
#[doc(hidden)]
pub fn hold_removal_places() -> Option<impl Drop> {
    if !places().is_empty() {
        return None;
    }
    let new = || UserId(uuid::Uuid::now_v7());
    let booked = [MOST_OF_ONE, MOST - MOST_OF_ONE].map(|count| {
        let targets: Vec<_> = (0..count).map(|_| new()).collect();
        Booked::new(new(), &targets).ok()
    });
    let [Some(mut all), Some(mut rest)] = booked else {
        return None;
    };
    all.targets.append(&mut rest.targets);
    Some(all)
}

pub(super) fn job_of(target: UserId) -> Option<Job> {
    places().get(&target).and_then(|place| place.job)
}

/// Leaves the rest of a member's messages to the job for them, whose span becomes as wide as both
/// together. `is_anew` when what was asked for before is over. True when there was no job yet, and
/// the caller has to start it.
pub(super) fn leave_to_job(target: UserId, new: Job, is_anew: bool) -> bool {
    let mut places = places();
    let place = places.entry(target).or_insert(Place {
        by: new.moderator,
        requests: 0,
        job: None,
    });
    let known = place.job;
    let mut job = new;
    if let Some(known) = known {
        job.version = known.version + 1;
        if !is_anew {
            job.window.0 = job.window.0.min(known.window.0);
            job.window.1 = job.window.1.max(known.window.1);
            job.left = job.left.max(known.left);
        }
    }
    place.job = Some(job);
    known.is_none()
}

/// Notes how much is left, unless the job was changed since `seen` was read.
pub(super) fn has_left(target: UserId, seen: Job, left: i64) {
    let mut places = places();
    let job = places.get_mut(&target).and_then(|place| place.job.as_mut());
    if let Some(job) = job.filter(|job| job.version == seen.version) {
        job.left = left;
    }
}

/// Ends the job. False when it was changed since `seen` was read, and it goes on.
pub(super) fn end(target: UserId, seen: Job) -> bool {
    let mut places = places();
    if let Some(place) = places.get_mut(&target) {
        if place.job.is_some_and(|job| job.version != seen.version) {
            return false;
        }
        place.job = None;
    }
    leave(&mut places, target);
    true
}

/// Says in the log what goes undone when the process ends now.
pub(crate) fn log_what_is_left() {
    let places = places();
    let jobs = places
        .iter()
        .filter_map(|(who, place)| Some((who, place.job?)));
    let (members, left): (Vec<_>, Vec<_>) =
        jobs.map(|(who, job)| (who.to_string(), job.left)).unzip();
    if members.is_empty() {
        return;
    }
    tracing::warn!(
        messages_at_most = left.iter().sum::<i64>(),
        members = members.join(" "),
        "messages of removed members stay, because the server stops"
    );
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;

    fn some(count: usize) -> Vec<UserId> {
        (0..count).map(|_| UserId(Uuid::now_v7())).collect()
    }

    #[test]
    fn nobody_takes_two_places_and_no_moderator_takes_all() {
        let (one, other) = (UserId(Uuid::now_v7()), UserId(Uuid::now_v7()));
        let many = some(MOST_OF_ONE);
        let first = Booked::new(one, &many).ok().unwrap();
        let again = Booked::new(one, &many).ok().expect("the same people again");
        assert!(Booked::new(one, &some(1)).is_err(), "more than a share");
        let rest = Booked::new(other, &some(MOST - MOST_OF_ONE)).ok().unwrap();
        assert!(Booked::new(UserId(Uuid::now_v7()), &some(1)).is_err());
        drop(first);
        assert!(places().contains_key(&many[0]), "the second still needs it");
        drop((again, rest));
        assert!(places().is_empty());
    }

    #[test]
    fn a_second_request_widens_the_first() {
        let (target, moderator) = (UserId(Uuid::now_v7()), UserId(Uuid::now_v7()));
        let job = |at, window, left| Job::new((moderator, at), window, left);
        assert!(leave_to_job(target, job(50, (10, 50), 7), false));
        let seen = job_of(target).unwrap();
        assert!(!leave_to_job(target, job(90, (60, 90), 5), false));
        let now = job_of(target).unwrap();
        assert_eq!((now.window, now.left, now.removed_at), ((10, 90), 7, 90));
        has_left(target, seen, 0);
        assert_eq!(job_of(target).unwrap().left, 7);
        assert!(!end(target, seen), "it ended with the first one");
        // Let back in between, so the first one is over.
        assert!(!leave_to_job(target, job(99, (95, 99), 5), true));
        let now = job_of(target).unwrap();
        assert_eq!((now.window, now.left), ((95, 99), 5));
        assert!(end(target, now) && job_of(target).is_none());
    }
}
