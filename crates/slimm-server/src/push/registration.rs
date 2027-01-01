// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Getting this server its own key from the push relay, so nobody has to ask for one by hand.
//!
//! With `SLIMM_PUSH_RELAY_URL` and no `SLIMM_PUSH_RELAY_KEY` the server asks the relay once, in
//! the background, and keeps the answer sealed. A key the relay later refuses is replaced, at most
//! once a day. When the next request may go out is stored before each one, so a server that
//! restarts in a loop asks no more often than one that runs. Decision 0168.

use std::time::Duration;

use serde::Deserialize;

use super::relay_key::RelayStanding;
use super::{Enabled, PushSender, relay};
use crate::store::{Store, now_ms};

pub(super) const FIRST_PAUSE: Duration = Duration::from_secs(30);
/// A relay that is down for a while gets a key request from each server within the hour.
const LONGEST_PAUSE: Duration = Duration::from_secs(60 * 60);
/// A relay that said no will say so again for a while.
const LONGEST_PAUSE_AFTER_NO: Duration = Duration::from_secs(6 * 60 * 60);
/// How much later than planned a try may start, so servers do not all come back at once.
const LATE_PERCENT: u32 = 25;
/// The wait after the database failed.
const STORE_PAUSE: Duration = Duration::from_secs(60);
/// A key is some fifty characters; anything much longer is not one.
const LONGEST_KEY: usize = 512;

#[derive(Deserialize)]
struct Registered {
    key: String,
}

struct NoKey {
    standing: RelayStanding,
    retry_after: Option<Duration>,
}

impl NoKey {
    fn is_a_no(&self) -> bool {
        !matches!(self.standing, RelayStanding::NoAnswer { .. })
    }
}

fn pause_after(tries: u32, (first, longest): (Duration, Duration)) -> Duration {
    let pause = first
        .saturating_mul(1 << tries.saturating_sub(1).min(16))
        .min(longest);
    let [spread] = crate::data_key::random_bytes::<1>();
    pause + pause * (u32::from(spread) % (LATE_PERCENT + 1)) / 100
}

fn millis(wait: Duration) -> i64 {
    const LONGEST: i64 = Store::LONGEST_RELAY_WAIT_MS;
    i64::try_from(wait.as_millis()).map_or(LONGEST, |ms| ms.min(LONGEST))
}

impl PushSender {
    /// Where this server stands with its relay.
    pub fn relay_standing(&self) -> RelayStanding {
        let inner = self.inner.as_ref();
        inner.map_or(RelayStanding::Off, |enabled| enabled.key.standing())
    }

    /// [`Self::new`] with an explicit first pause between two requests for a key, for tests.
    pub fn with_registration_pause(mut self, pause: Duration) -> Self {
        self.registration_pause = pause;
        self
    }

    /// Takes up the key an earlier start got, so that push is on before the first request.
    pub async fn recall_relay_key(&self, store: &Store) {
        let Some(enabled) = self.inner.as_ref().filter(|enabled| enabled.key.is_own()) else {
            return;
        };
        match store.relay_key(&enabled.relay_url).await {
            Ok(row) => {
                if let Some(key) = row.key {
                    enabled.key.adopt(&key);
                }
            }
            Err(err) => tracing::warn!(error = %err, "push: could not read the relay key"),
        }
    }
}

/// Gets a key whenever this server has none that works, for the server's life. Nothing to do for
/// a server without a relay or with a key of its operator's.
pub fn spawn_relay_registration(push: &PushSender, store: Store) {
    let Some(enabled) = push.inner.clone().filter(|enabled| enabled.key.is_own()) else {
        return;
    };
    enabled.key.is_missing_because(RelayStanding::Registering);
    let first_pause = push.registration_pause;
    crate::blocking::detached(async move {
        loop {
            enabled.key.is_needed().await;
            if let Err(err) = step(&enabled, &store, first_pause).await {
                tracing::warn!(error = %err, "push: could not look after the relay key");
                tokio::time::sleep(STORE_PAUSE).await;
            }
        }
    });
}

/// Waits for the next try or makes it.
async fn step(enabled: &Enabled, store: &Store, first_pause: Duration) -> anyhow::Result<()> {
    let relay_url = &enabled.relay_url;
    let row = store.relay_key(relay_url).await?;
    if let Some(key) = &row.key
        && enabled.key.current().as_deref() != Some(key)
    {
        enabled.key.adopt(key);
        return Ok(());
    }
    let wait = row.wait_ms(now_ms());
    if wait > 0 {
        if enabled.key.standing() == RelayStanding::Registering {
            let tries = row.tries;
            enabled
                .key
                .is_missing_because(RelayStanding::NoAnswer { tries });
        }
        let wait = Duration::from_millis(wait.unsigned_abs());
        // A refused key can be accepted again meanwhile, so the wait is over then too.
        tokio::time::sleep(wait.min(LONGEST_PAUSE)).await;
        return Ok(());
    }
    // A server that fell asleep now would lose the key that is on its way.
    let _asking = crate::sleep::work::task("push_key");
    let tries = row.tries.saturating_add(1);
    let pause = pause_after(tries, (first_pause, LONGEST_PAUSE));
    let now = now_ms();
    if !store
        .begin_relay_try((relay_url, row.is_lost), now, now + millis(pause))
        .await?
    {
        return Ok(());
    }
    match register(enabled, tries).await {
        Ok(key) => {
            enabled.key.adopt(&key);
            tracing::info!("push: the relay gave this server its key; push notifications are on");
            keep(store, (relay_url, row.is_lost), &key).await;
        }
        Err(no_key) => {
            tracing::warn!(standing = ?no_key.standing, tries, "push: no key from the relay yet");
            enabled.key.is_missing_because(no_key.standing);
            let pause = if no_key.is_a_no() {
                let slower = (first_pause.saturating_mul(120), LONGEST_PAUSE_AFTER_NO);
                pause_after(tries, slower)
            } else {
                pause
            };
            let pause = pause.max(no_key.retry_after.unwrap_or_default());
            store
                .postpone_relay_try(relay_url, now_ms() + millis(pause))
                .await?;
        }
    }
    Ok(())
}

/// The key exists only here until it is stored, and every start without it takes another one.
async fn keep(store: &Store, relay: (&str, bool), key: &str) {
    while let Err(err) = store.keep_relay_key(relay, key, now_ms()).await {
        tracing::warn!(error = %err, "push: could not store the relay key; trying again");
        tokio::time::sleep(STORE_PAUSE).await;
    }
}

/// Asks for a key. The relay takes a `publicUrl` as a label for its own list and needs none, so
/// the request says nothing about this Space.
async fn register(enabled: &Enabled, tries: u32) -> Result<String, NoKey> {
    let no_answer = |retry_after| NoKey {
        standing: RelayStanding::NoAnswer { tries },
        retry_after,
    };
    let url = format!("{}/v1/register", enabled.relay_url);
    let request = enabled.http.post(url).json(&serde_json::json!({}));
    let mut response = request.send().await.map_err(|_| no_answer(None))?;
    let status = response.status().as_u16();
    match status {
        200..=299 => {}
        408 | 425 | 429 | 500.. => return Err(no_answer(relay::retry_after(&response))),
        _ => {
            return Err(NoKey {
                standing: match status {
                    403 => RelayStanding::Full,
                    _ => RelayStanding::NotARelay { status },
                },
                retry_after: relay::retry_after(&response),
            });
        }
    }
    let body = relay::read_capped(&mut response)
        .await
        .map_err(|_| no_answer(None))?;
    serde_json::from_slice::<Registered>(&body)
        .map(|registered| registered.key)
        .ok()
        .filter(|key| is_a_key(key))
        .ok_or(NoKey {
            standing: RelayStanding::NotARelay { status },
            retry_after: None,
        })
}

/// It goes into a header, so nothing else may pass.
fn is_a_key(key: &str) -> bool {
    (1..=LONGEST_KEY).contains(&key.len()) && key.bytes().all(|b| b.is_ascii_graphic())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_pauses_grow_and_end_at_the_longest() {
        let bounds = (FIRST_PAUSE, LONGEST_PAUSE);
        for (tries, seconds) in [(1, 30), (2, 60), (3, 120), (7, 1920), (8, 3600), (99, 3600)] {
            let pause = pause_after(tries, bounds).as_secs();
            assert!(
                (seconds..=seconds * 5 / 4).contains(&pause),
                "{tries}: {pause}"
            );
        }
    }

    #[test]
    fn only_what_fits_a_header_is_a_key() {
        assert!(is_a_key("smr_0123abc"));
        let long = "k".repeat(LONGEST_KEY + 1);
        for wrong in ["", "two words", "line\nbreak", "sch\u{f6}n", &long] {
            assert!(!is_a_key(wrong), "{wrong:?}");
        }
    }
}
