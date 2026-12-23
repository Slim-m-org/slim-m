// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord-compatible bot API against the real router. Every reply a test reads is held
//! against Discord's own published description (fixtures/discord-api.json).

#[path = "../support/mod.rs"]
mod support;

mod as_bots_write;
mod audit_hidden;
mod audit_log;
mod bans;
mod bot_tokens;
mod calls;
mod calls_in_trouble;
mod channel_edit;
mod clearing;
mod command_cause;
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
mod form_kinds;
mod gateway;
mod guild;
mod guild_edit;
mod hidden;
mod interactions;
mod invites;
mod kept_rights;
mod kept_rights_given;
mod layout_edits;
mod layout_guards;
mod layout_spoilers;
mod layouts;
mod leaving;
mod limits;
mod member_edit;
mod messages;
mod moves_at_once;
mod not_here;
mod numbers;
mod numbers_of_places;
mod overwrites;
mod picked_menus;
mod place_events;
mod polls;
mod private_answers;
mod private_thread_people;
mod private_thread_room;
mod private_threads;
mod renumbered;
mod role_edit;
mod shared;
mod socket;
mod threads;
mod tokens;
mod typed_commands;
mod voice;
mod webhook_posts;
mod webhooks;
mod world;
