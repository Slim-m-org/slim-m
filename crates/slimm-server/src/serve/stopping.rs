// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a live socket, which outlives its request, learns that the server stops.

use std::convert::Infallible;

use axum::extract::FromRequestParts;
use axum::http::request::Parts;
use tokio::sync::watch;

/// Comes with every request. The server waits a moment for whoever still holds one, so that a
/// socket can say goodbye.
#[derive(Clone)]
pub(crate) struct Stopping(watch::Receiver<bool>);

impl Stopping {
    pub(super) fn new(told: watch::Receiver<bool>) -> Self {
        Self(told)
    }

    /// Resolves once the server stops, and never for one that falls asleep.
    pub(crate) async fn begun(&mut self) {
        // Without the word it is asleep, and its sockets are left to the door.
        if self.0.wait_for(|stops| *stops).await.is_err() {
            std::future::pending().await
        }
    }
}

/// [`Stopping`] where the server was started by [`super::serve`]; elsewhere it never begins.
pub(crate) struct MaybeStopping(Option<Stopping>);

impl MaybeStopping {
    pub(crate) async fn begun(&mut self) {
        match &mut self.0 {
            Some(stopping) => stopping.begun().await,
            None => std::future::pending().await,
        }
    }
}

impl<S: Sync> FromRequestParts<S> for MaybeStopping {
    type Rejection = Infallible;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Infallible> {
        Ok(Self(parts.extensions.remove::<Stopping>()))
    }
}
