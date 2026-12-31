// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A made-up Discord for the importer's tests and speed runs. Every server,
//! person, message and file is a function of the seed, so five million messages
//! take no storage and a test can work out what an import has to hold.
//! Limits and headers follow what the documentation says and what one bot
//! measured on the real service; `docs/discord-compat/speed.md` has both.

pub mod cdn;
pub mod faults;
pub mod form;
pub mod gateway;
pub mod host;
pub mod limits;
pub mod messages;
pub mod parts;
pub mod people;
pub mod rest;
pub mod seed;
pub mod sessions;
pub mod signin;
pub mod text;
pub mod world;

pub use faults::Faults;
pub use limits::Limits;
pub use rest::changes::Overwrite;
pub use rest::webhooks::Webhook;
pub use rest::{Fake, serve};
pub use world::{Spec, World};
