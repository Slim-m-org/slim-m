// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord-compatible bot API against the real router. Every reply a test reads is held
//! against Discord's own published description (fixtures/discord-api.json).

#[path = "../support/mod.rs"]
mod support;

mod audit_hidden;
mod audit_log;
mod bans;
mod clearing;
mod command_delivery;
mod commands;
mod coverage;
mod cut_off;
mod description;
mod emoji;
mod emoji_and_text;
mod expressions;
mod file_edits;
mod files;
mod gateway;
mod guild;
mod hidden;
mod interactions;
mod leaving;
mod limits;
mod member_edit;
mod messages;
mod numbers;
mod numbers_of_places;
mod polls;
mod private_answers;
mod renumbered;
mod role_edit;
mod shared;
mod socket;
mod tokens;
mod typed_commands;
mod voice;
mod webhook_posts;
mod webhooks;
mod world;
