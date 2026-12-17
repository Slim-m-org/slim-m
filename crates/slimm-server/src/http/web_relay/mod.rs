// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The realtime relay behind a module's web app (decision 0149): tickets that open a socket,
//! rooms of seats in memory, and the socket itself. It passes small messages between the people
//! who have the same app open in one channel and never reads what they say.

mod access;
mod bucket;
mod data;
mod frames;
mod pending;
mod registry;
mod saves;
mod socket;
mod tickets;
mod timing;

pub(crate) use access::{approved, channel, may_play, open};
pub use registry::Relay;
pub(super) use socket::upgrade;
pub(crate) use tickets::Grant;
pub use timing::Timing;
