// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A socket that outlives this server: the front door keeps the app's end while the server sleeps
//! and has the next one take it up (docs/internals.md, "Sleeping between visits").

use std::sync::{Mutex, MutexGuard, PoisonError};

use axum::extract::FromRequestParts;
use axum::http::request::Parts;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::canvas_watch::CanvasWatch;
use super::signals::{PresenceGuard, Viewing};
use crate::http::AppState;
use crate::ids::SessionId;
use crate::sleep::parking::{self, Order, Sleep, Standing};
use crate::sleep::work::{self, Link};
use crate::store::{SessionContext, Store};

/// On every socket the door opens, for an app or to take up a parked one.
const HEADER: &str = "x-slimm-door";
const SEALED_FOR: &str = "a parked socket";

/// The connection of a socket that came in where the front door does.
pub(super) struct FromDoor {
    /// Only when the door marked it as one it can hold while the server sleeps.
    pub(super) holds: Option<Link>,
    pub(super) any: Option<Link>,
}

impl<S: Sync> FromRequestParts<S> for FromDoor {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Self::Rejection> {
        // The link is there only for a connection that came in where the door is.
        let link = parts.extensions.get::<Link>().cloned();
        let is_marked = parts.headers.contains_key(HEADER);
        Ok(Self {
            holds: link.clone().filter(|_| is_marked),
            any: link,
        })
    }
}

/// Whether the door speaks for itself: for an app it always names the app's address.
pub(crate) fn is_door_itself(parts: &Parts) -> bool {
    let came_by_door = parts.extensions.get::<Link>().is_some();
    came_by_door
        && parts.headers.contains_key(HEADER)
        && !parts.headers.contains_key("x-forwarded-for")
}

/// What this server and the front door say to each other on a socket, and never to an app.
#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub(crate) enum DoorFrame {
    /// The last frame of a socket the door goes on holding.
    Park { state: String },
    /// The door's first frame, in place of a hello, on a socket that was parked.
    Resume {
        state: String,
        /// The app's last ping that the door answered meanwhile.
        #[serde(default)]
        last_ping: Option<i64>,
    },
    /// The answer: durable events since the start, and one more if some may have been missed
    /// before the sleep. So 0 means that none was missed.
    Resumed { published: u64 },
}

/// Everything the next server needs to go on where this one stops.
#[derive(Serialize, Deserialize)]
pub(super) struct Parked {
    sleep: Sleep,
    /// How many durable events the socket had heard.
    heard: Option<u64>,
    session: Uuid,
    pub(super) standing: Standing,
    pub(super) reports_activity: bool,
    pub(super) viewing: Viewing,
    pub(super) canvases: Option<Vec<String>>,
}

impl Parked {
    /// The state of a socket this very server may take up, or `None`.
    pub(super) fn open(store: &Store, sealed: &str) -> Option<Self> {
        let opened = store.open_from_door(SEALED_FOR, sealed).ok()?;
        let parked: Self = serde_json::from_str(&opened).ok()?;
        parked.sleep.is_the_last().then_some(parked)
    }

    pub(super) fn session_id(&self) -> SessionId {
        SessionId(self.session)
    }

    /// `published` by this server, and one more if the socket may have missed one of the last.
    pub(super) fn missed(&self, published: u64) -> u64 {
        published.saturating_add(u64::from(parking::has_missed_some(self.heard)))
    }

    pub(super) fn is_of(&self, ctx: &SessionContext) -> bool {
        (self.standing.user, self.standing.device) == (ctx.user_id.0, ctx.device_id.0)
    }
}

/// What a socket is like the moment it is left, sealed.
pub(super) fn seal(
    store: &Store,
    (order, session): (Order, SessionId),
    presence: &PresenceGuard,
    watch: &CanvasWatch,
    reports_activity: bool,
) -> anyhow::Result<String> {
    let parked = Parked {
        sleep: order.sleep,
        heard: Some(order.heard),
        session: session.0,
        standing: presence.standing(),
        reports_activity,
        viewing: presence.viewing(),
        canvases: watch.declared(),
    };
    store.seal_for_door(SEALED_FOR, &serde_json::to_string(&parked)?)
}

/// People whose sockets the door still holds. Until those are back their owners count as here,
/// or whoever asks first after a wake would see them all as gone.
static EXPECTED: Mutex<Vec<(Standing, PresenceGuard)>> = Mutex::new(Vec::new());

fn expected() -> MutexGuard<'static, Vec<(Standing, PresenceGuard)>> {
    EXPECTED.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Holds the places of `parked` for a moment; whoever is not back by then is told as gone.
pub(crate) async fn expect(state: &AppState, parked: Vec<Standing>) {
    if parked.is_empty() {
        return;
    }
    work::expect_sockets();
    for standing in parked {
        let place = PresenceGuard::take_up(state, &standing).await;
        expected().push((standing, place));
    }
    crate::blocking::detached(async {
        let back = tokio::time::timeout(parking::PATIENCE, work::sockets_back()).await;
        if back.is_err() {
            wait_no_longer();
        }
    });
}

/// Whoever is not back by now is told as gone, and what waited for them goes on.
pub(crate) fn wait_no_longer() {
    let gone = std::mem::take(&mut *expected());
    if gone.is_empty() {
        return;
    }
    tracing::info!(
        sockets = gone.len(),
        "the front door did not bring every socket back"
    );
    drop(gone);
    work::sockets_are_back();
}

/// The socket of `standing` is here again and holds its place itself.
pub(super) fn returned(standing: &Standing) {
    let mut expected = expected();
    let place = expected
        .iter()
        .position(|(held, _)| (held.user, held.device) == (standing.user, standing.device));
    if let Some(place) = place {
        expected.swap_remove(place).1.leave_quietly();
        if expected.is_empty() {
            work::sockets_are_back();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parts(headers: &[&str], link: Option<Link>) -> Parts {
        let mut request = axum::http::Request::new(());
        for name in headers {
            let name = axum::http::HeaderName::from_bytes(name.as_bytes()).unwrap();
            request.headers_mut().insert(name, "1".parse().unwrap());
        }
        if let Some(link) = link {
            request.extensions_mut().insert(link);
        }
        request.into_parts().0
    }

    #[test]
    fn only_the_door_without_an_app_behind_it_counts_as_the_door() {
        let link = || Some(work::connection().link());
        assert!(is_door_itself(&parts(&[HEADER], link())));
        assert!(!is_door_itself(&parts(
            &[HEADER, "x-forwarded-for"],
            link()
        )));
        assert!(!is_door_itself(&parts(&[], link())));
        assert!(
            !is_door_itself(&parts(&[HEADER], None)),
            "anybody can write a header"
        );
    }
}
