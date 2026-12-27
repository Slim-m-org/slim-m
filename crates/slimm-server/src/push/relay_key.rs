// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The key pushes go out with, which may arrive or change while the server runs.

use std::sync::Arc;

use tokio::sync::watch;

/// Where a server stands with its push relay, for `/version` and the admin alert.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RelayStanding {
    /// No relay is set, or this server does not ask it for a key.
    Off,
    /// Asking for the first key, with no answer yet.
    Registering,
    /// Still without a key, after this many tries that got no usable answer.
    NoAnswer {
        tries: u32,
    },
    /// Still without a key: the relay gives out none, most likely because it is full.
    Full,
    /// Still without a key: something at that address answered with this status.
    NotARelay {
        status: u16,
    },
    Ready,
    /// The relay does not accept the key. One this server got for itself is replaced.
    KeyRefused {
        is_own: bool,
    },
}

#[derive(Clone)]
struct Held {
    key: Option<Arc<str>>,
    standing: RelayStanding,
}

/// Not `Debug`, so the key cannot reach a log.
pub(super) struct RelayKey {
    held: watch::Sender<Held>,
    is_own: bool,
}

impl RelayKey {
    /// The operator's own key, which nothing here ever replaces.
    pub(super) fn given(key: &str) -> Self {
        Self::holding(Some(key.into()), RelayStanding::Ready, false)
    }

    /// None yet; this server gets it from the relay.
    pub(super) fn to_be_asked_for() -> Self {
        Self::holding(None, RelayStanding::Off, true)
    }

    fn holding(key: Option<Arc<str>>, standing: RelayStanding, is_own: bool) -> Self {
        let held = watch::Sender::new(Held { key, standing });
        Self { held, is_own }
    }

    pub(super) fn is_own(&self) -> bool {
        self.is_own
    }

    pub(super) fn current(&self) -> Option<Arc<str>> {
        self.held.borrow().key.clone()
    }

    pub(super) fn standing(&self) -> RelayStanding {
        self.held.borrow().standing
    }

    pub(super) fn adopt(&self, key: &str) {
        self.held.send_replace(Held {
            key: Some(key.into()),
            standing: RelayStanding::Ready,
        });
    }

    /// Says why there is no key; one that was refused stays refused until a new one is here.
    pub(super) fn is_missing_because(&self, standing: RelayStanding) {
        self.held.send_if_modified(|held| {
            let changes = held.key.is_none() && held.standing != standing;
            if changes {
                held.standing = standing;
            }
            changes
        });
    }

    /// The relay answered 401 to `used`; an answer about a key replaced meanwhile says nothing.
    pub(super) fn was_refused(&self, used: &str) {
        let refused = RelayStanding::KeyRefused {
            is_own: self.is_own,
        };
        let is_news = self.stands(used, refused);
        if is_news && self.is_own {
            tracing::warn!("push: the relay does not accept this server's key any more");
        } else if is_news {
            tracing::warn!("push: the relay does not accept the key in SLIMM_PUSH_RELAY_KEY");
        }
    }

    pub(super) fn was_accepted(&self, used: &str) {
        self.stands(used, RelayStanding::Ready);
    }

    fn stands(&self, used: &str, standing: RelayStanding) -> bool {
        self.held.send_if_modified(|held| {
            let changes = held.key.as_deref() == Some(used) && held.standing != standing;
            if changes {
                held.standing = standing;
            }
            changes
        })
    }

    pub(super) async fn is_here(&self) {
        self.once(|held| held.key.is_some()).await;
    }

    /// Ends when there is no key, or only a refused one.
    pub(super) async fn is_needed(&self) {
        self.once(|held| held.standing != RelayStanding::Ready)
            .await;
    }

    async fn once(&self, holds: impl FnMut(&Held) -> bool) {
        // The sender lives in `self`, so the wait cannot fail.
        let _ = self.held.subscribe().wait_for(holds).await;
    }
}
