// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An HTTP client that is made when somebody first fetches something with it.

use std::ops::Deref;
use std::sync::LazyLock;

use reqwest::Client;

/// Reading the certificates it trusts costs a client 10 ms, and a server that wakes for one message
/// would pay that for each of them.
pub(crate) struct LazyClient(LazyLock<Client, Box<dyn FnOnce() -> Client + Send>>);

impl LazyClient {
    pub(crate) fn new(build: impl FnOnce() -> Client + Send + 'static) -> Self {
        Self(LazyLock::new(Box::new(build)))
    }
}

impl Deref for LazyClient {
    type Target = Client;

    fn deref(&self) -> &Client {
        &self.0
    }
}
