// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling of channels in the order they were changed in.
//!
//! What is told of a channel is the whole of it, its place among the others included. Of two
//! changes stored one after the other the older one must not be told last, or everybody who
//! listens keeps it until they load the list again.

use std::sync::Arc;

use tokio::sync::{Mutex, OwnedMutexGuard};

use super::Hub;

#[derive(Clone, Default)]
pub(super) struct ChannelNews(Arc<Mutex<()>>);

impl Hub {
    /// To be held from before a change to a channel is stored until it is told.
    pub async fn channel_news(&self) -> OwnedMutexGuard<()> {
        self.channel_news.0.clone().lock_owned().await
    }
}
