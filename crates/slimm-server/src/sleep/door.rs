// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How the server asks its accept loop to stop listening, which only that loop can do without
//! losing somebody who arrives at the same moment.

use tokio::sync::{mpsc, oneshot};

use super::work;
use crate::serve::{Listener, Stream};

/// The accept loop's end.
pub(crate) struct Door(Option<mpsc::Receiver<Ask>>);

/// The end of whoever wants to sleep.
pub(crate) struct Doorbell(mpsc::Sender<Ask>);

/// One question whether the listener may go.
pub(crate) struct Ask {
    terms: work::Terms,
    answer: oneshot::Sender<bool>,
}

pub(crate) fn pair() -> (Doorbell, Door) {
    let (ask, asked) = mpsc::channel(1);
    (Doorbell(ask), Door(Some(asked)))
}

impl Door {
    /// A door nobody rings at, for a server that does not sleep.
    pub(crate) fn shut() -> Self {
        Self(None)
    }

    pub(crate) async fn asked(&mut self) -> Ask {
        if let Some(asks) = &mut self.0
            && let Some(ask) = asks.recv().await
        {
            return ask;
        }
        std::future::pending().await
    }
}

impl Doorbell {
    /// Whether the accept loop has stopped listening; from then on nobody reaches this process.
    pub(crate) async fn may_close(&self, terms: work::Terms) -> bool {
        let (answer, answered) = oneshot::channel();
        if self.0.send(Ask { terms, answer }).await.is_err() {
            return false;
        }
        answered.await.unwrap_or(false)
    }
}

/// What the accept loop does after an [`Ask`].
pub(crate) enum Next {
    /// Drop the listener: nobody waits, and nobody is here.
    Close,
    Go,
    /// Somebody was waiting already and comes first.
    Serve(Stream, std::net::SocketAddr),
}

impl Ask {
    /// Decides in the accept loop itself, so that no connection can begin between the look and the end.
    pub(crate) fn settle(self, listener: &Listener) -> Next {
        let next = match listener.waiting() {
            Ok(Some((stream, peer))) => Next::Serve(stream, peer),
            Ok(None) if work::counts(self.terms).because.is_empty() => Next::Close,
            Ok(None) => Next::Go,
            Err(error) => {
                tracing::warn!(%error, "could not see whether a connection waits");
                Next::Go
            }
        };
        let is_closed = matches!(next, Next::Close);
        // Nobody waits for the answer any more: then nothing would end the process.
        if self.answer.send(is_closed).is_err() && is_closed {
            return Next::Go;
        }
        next
    }
}
