// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The clocks the relay runs on.

use std::time::Duration;

/// How long the relay waits at each step; tests shorten them.
#[derive(Debug, Clone, Copy)]
pub struct Timing {
    /// How long a new connection has to say hello.
    pub hello: Duration,
    /// How often the server pings a quiet connection.
    pub ping_every: Duration,
    /// How long a connection may be silent before it is dropped.
    pub silent_after: Duration,
    /// How long a dropped seat may be taken back.
    pub resume_window: Duration,
    /// How long a dropped host keeps the role while others are connected.
    pub host_grace: Duration,
    /// How often a connection's access is checked again.
    pub recheck_every: Duration,
    /// How long a ticket is good for.
    pub ticket_ttl: Duration,
}

impl Default for Timing {
    fn default() -> Self {
        Self {
            hello: Duration::from_secs(10),
            ping_every: Duration::from_secs(20),
            silent_after: Duration::from_secs(45),
            resume_window: Duration::from_secs(30),
            host_grace: Duration::from_secs(3),
            recheck_every: Duration::from_secs(30),
            ticket_ttl: Duration::from_secs(120),
        }
    }
}
