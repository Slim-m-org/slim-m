// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use super::*;

#[test]
fn burst_is_allowed_then_refused() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (burst, _) = Class::Password.budget();
    for i in 0..burst as usize {
        assert!(
            limiter.check_at(Class::Password, "1.2.3.4", now),
            "request {i} within the burst should pass"
        );
    }
    assert!(
        !limiter.check_at(Class::Password, "1.2.3.4", now),
        "the request past the burst is refused"
    );
}

/// A playing module scene must not be able to spend the allowance a
/// person needs to send a message.
///
/// Both module routes charged [`Class::Write`] until 2026-09-12, which is
/// exactly what this asserts is no longer true: a Game of Life left
/// running exhausted the write bucket, so it failed itself and would have
/// taken message sends down with it. Separate buckets, separate fates.
#[test]
fn exhausting_the_module_budget_leaves_writes_alone() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (module_burst, _) = Class::Module.budget();

    // Spend every module token this account has, and then some.
    for _ in 0..(module_burst as usize * 2) {
        limiter.check_at(Class::Module, "1.2.3.4", now);
    }
    assert!(
        !limiter.check_at(Class::Module, "1.2.3.4", now),
        "the module bucket should be empty by now"
    );

    assert!(
        limiter.check_at(Class::Write, "1.2.3.4", now),
        "sending a message must not be refused because a board was playing"
    );
}

/// The other direction, so the separation is not a one-way accident: a
/// person writing hard does not stop a board mid-frame either.
#[test]
fn exhausting_the_write_budget_leaves_modules_alone() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (write_burst, _) = Class::Write.budget();
    for _ in 0..(write_burst as usize * 2) {
        limiter.check_at(Class::Write, "1.2.3.4", now);
    }
    assert!(!limiter.check_at(Class::Write, "1.2.3.4", now));
    assert!(
        limiter.check_at(Class::Module, "1.2.3.4", now),
        "a playing board should survive somebody typing fast"
    );
}

/// Sized for an animating scene rather than inherited. Play asks roughly
/// every 130ms, so a refill below about 7.7/s means it spends its life
/// backing off; a ceiling above Canvas would be charging less for a
/// sandboxed execution than for a row write.
#[test]
fn the_module_budget_suits_a_playing_scene() {
    let (burst, refill) = Class::Module.budget();
    assert!(
        refill >= 7.7,
        "a playing scene ticks faster than {refill}/s"
    );
    assert!(
        refill <= Class::Canvas.budget().1,
        "a wasm execution should not be cheaper than a canvas write"
    );
    assert!(burst >= refill, "a burst below the refill is not a burst");
}

/// The `/metrics` counters: admitted and refused are counted separately,
/// not the same event read twice. Mutation-tested: always incrementing
/// `admitted` regardless of outcome leaves every other test in this
/// module green and fails only this one, on the `refused` assertion.
#[test]
fn counts_separates_admitted_from_refused() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (burst, _) = Class::Password.budget();
    for _ in 0..burst as usize {
        assert!(limiter.check_at(Class::Password, "counted", now));
    }
    assert!(!limiter.check_at(Class::Password, "counted", now));

    let counts = limiter.counts();
    let password = counts
        .iter()
        .find(|(class, _)| *class == Class::Password)
        .map(|(_, count)| *count)
        .expect("Password is in Class::ALL");
    assert_eq!(password.admitted, burst as u64);
    assert_eq!(password.refused, 1);

    // A class nothing has touched answers zero, not absent.
    let untouched = counts
        .iter()
        .find(|(class, _)| *class == Class::Upload)
        .map(|(_, count)| *count)
        .expect("Upload is in Class::ALL");
    assert_eq!(untouched.admitted, 0);
    assert_eq!(untouched.refused, 0);
}

#[test]
fn tokens_refill_over_time() {
    let limiter = RateLimiter::new();
    let start = Instant::now();
    let (burst, refill) = Class::Password.budget();
    for _ in 0..burst as usize {
        assert!(limiter.check_at(Class::Password, "k", start));
    }
    assert!(!limiter.check_at(Class::Password, "k", start));

    // Exactly one token's worth of time restores exactly one request.
    let later = start + Duration::from_secs_f64(1.0 / refill);
    assert!(limiter.check_at(Class::Password, "k", later));
    assert!(!limiter.check_at(Class::Password, "k", later));
}

#[test]
fn keys_and_classes_are_independent() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (burst, _) = Class::Password.budget();
    for _ in 0..burst as usize {
        assert!(limiter.check_at(Class::Password, "a", now));
    }
    assert!(!limiter.check_at(Class::Password, "a", now));
    // A different caller is unaffected.
    assert!(limiter.check_at(Class::Password, "b", now));
    // So is the same caller in a different class.
    assert!(limiter.check_at(Class::Write, "a", now));
}

#[test]
fn idle_buckets_are_swept() {
    let limiter = RateLimiter::new();
    let start = Instant::now();
    assert!(limiter.check_at(Class::Write, "gone", start));
    assert_eq!(limiter.tracked(), 1);

    // Past the idle TTL, a later touch sweeps the stale bucket.
    let later = start + IDLE_TTL + SWEEP_INTERVAL;
    assert!(limiter.check_at(Class::Write, "fresh", later));
    assert_eq!(limiter.tracked(), 1, "the idle bucket was swept");
}

#[test]
fn a_spent_slow_refill_bucket_survives_the_idle_sweep() {
    let limiter = RateLimiter::new();
    let start = Instant::now();
    let (burst, _) = Class::SignInAlert.budget();
    for _ in 0..burst as usize {
        assert!(limiter.check_at(Class::SignInAlert, "u:a", start));
    }
    let later = start + IDLE_TTL + SWEEP_INTERVAL;
    assert!(limiter.check_at(Class::Write, "other", later));
    assert!(
        !limiter.check_at(Class::SignInAlert, "u:a", later),
        "the idle sweep handed back a spent budget"
    );
}

#[test]
fn a_spent_slow_refill_bucket_survives_a_full_map_reclaim() {
    let limiter = RateLimiter::new();
    let start = Instant::now();
    let (burst, _) = Class::SignInAlert.budget();
    for _ in 0..burst as usize {
        assert!(limiter.check_at(Class::SignInAlert, "u:a", start));
    }
    let mut buckets = std::mem::take(&mut limiter.state.lock().unwrap().buckets);
    capacity::reclaim(&mut buckets, start + IDLE_TTL * 2);
    assert_eq!(
        buckets.len(),
        1,
        "reclaim dropped a bucket that was still spent"
    );
}

/// `check_at` is `check_weighted_at` at cost 1.0, not a second code path,
/// so this is what actually proves the refactor kept every existing
/// caller's behaviour: two big frames spend the burst exactly as two big
/// requests would.
#[test]
fn weighted_cost_is_charged_per_call() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (burst, _) = Class::CanvasStrokePreview.budget();
    let half = burst / 2.0;
    assert!(limiter.check_weighted_at(Class::CanvasStrokePreview, "a", half, now));
    assert!(limiter.check_weighted_at(Class::CanvasStrokePreview, "a", half, now));
    assert!(
        !limiter.check_weighted_at(Class::CanvasStrokePreview, "a", 1.0, now),
        "the burst is fully spent"
    );
}

/// A frame nobody's own throttle could have produced is refused outright,
/// on its own, rather than partially admitted against an
/// under-provisioned bucket.
#[test]
fn a_cost_larger_than_the_burst_is_always_refused() {
    let limiter = RateLimiter::new();
    let (burst, _) = Class::CanvasStrokePreview.budget();
    assert!(!limiter.check_weighted_at(
        Class::CanvasStrokePreview,
        "a",
        burst + 1.0,
        Instant::now(),
    ));
}

/// The property the byte-rate cap exists for: a caller sending many small
/// frames survives longer than one sending the same total bytes in fewer,
/// larger ones - the opposite of a per-request cap, which would treat
/// both identically. Mutation-tested by hand: reverting
/// `check_weighted_at` to always charge 1.0 regardless of `cost` makes
/// both assertions below pass identically, which is exactly the
/// regression this test is for.
#[test]
fn many_small_frames_cost_less_than_few_large_ones_of_the_same_total() {
    let limiter = RateLimiter::new();
    let now = Instant::now();
    let (burst, _) = Class::CanvasStrokePreview.budget();

    let small_admitted = (0..1000)
        .filter(|_| limiter.check_weighted_at(Class::CanvasStrokePreview, "small", 1.0, now))
        .count();
    let large_admitted = (0..1000)
        .filter(|_| limiter.check_weighted_at(Class::CanvasStrokePreview, "large", burst, now))
        .count();

    assert!(small_admitted > large_admitted);
    assert_eq!(
        large_admitted, 1,
        "the first full-burst frame spends it all"
    );
}

#[test]
fn a_refusal_says_how_long_until_the_next_token() {
    let limiter = RateLimiter::new();
    let start = Instant::now();
    let (burst, refill) = Class::Password.budget();
    for _ in 0..burst as usize {
        assert!(limiter.admit_at(Class::Password, "k", 1.0, start).is_ok());
    }
    let wait = limiter
        .admit_at(Class::Password, "k", 1.0, start)
        .unwrap_err();
    assert_eq!(wait, RetryAfter((1.0 / refill).ceil().max(1.0) as u64));
    let later = start + Duration::from_secs(wait.0);
    assert!(
        limiter.admit_at(Class::Password, "k", 1.0, later).is_ok(),
        "waiting the advertised time is enough"
    );
}
