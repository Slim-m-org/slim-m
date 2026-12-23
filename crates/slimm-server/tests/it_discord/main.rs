// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord-compatible bot API against the real router. Every reply a test reads is held
//! against Discord's own published description (fixtures/discord-api.json).

#[path = "../support/mod.rs"]
mod support;

mod audit_hidden;
mod audit_log;
mod bans;
mod calls;
mod calls_in_trouble;
mod clearing;
mod command_cause;
mod command_delivery;
mod commands;
mod coverage;
mod cut_off;
mod description;
mod emoji_and_text;
mod files;
mod form_kinds;
mod gateway;
mod guild;
mod hidden;
mod interactions;
mod layout_edits;
mod layout_guards;
mod layout_spoilers;
mod layouts;
mod leaving;
mod limits;
mod member_edit;
mod messages;
mod numbers;
mod numbers_of_places;
mod picked_menus;
mod private_answers;
mod renumbered;
mod role_edit;
mod shared;
mod socket;
mod tokens;
mod typed_commands;
mod voice;
mod world;
