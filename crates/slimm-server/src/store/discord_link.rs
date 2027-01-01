// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the sync with a Discord server writes down. The engine is
//! `crate::discord::link`; docs/discord-compat/design.md says how it works.
//!
//! What has to cross is noted by triggers of migration 0522, so no other code knows of it.

mod channels;
mod counted;
mod echoes;
mod edits;
mod held;
mod hosted;
mod inbound;
mod jobs;
mod marks;
mod members;
mod openings;
mod outbox;
mod pairs;
mod people;
mod replies;
mod rights;
mod unsettled;
mod withheld;

pub(crate) use channels::{Arming, Base, LinkedChannel, Look, Mode};
pub(crate) use counted::Reacted;
pub(crate) use echoes::Carried;
pub(crate) use held::Admission;
pub(crate) use inbound::Noted;
pub(crate) use jobs::{Cursor, Link, LinkState, NewLink, Side};
pub(crate) use members::Membership;
pub(crate) use openings::Start;
pub(crate) use outbox::{Aside, Line, Waiting};
pub(crate) use pairs::{Hook, Pair, PairState};
pub(crate) use people::{Writer, number_of};
pub(crate) use replies::ReplyState;
pub use replies::{OnDiscord, ToDiscord};
pub(super) use replies::{SeenLink, send_to_discord};
pub(crate) use rights::Sight;
pub(crate) use unsettled::Unsettled;
