// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord-compatible bot API against the real router. Every reply a test reads is held
//! against Discord's own published description (fixtures/discord-api.json).

#[path = "../support/mod.rs"]
mod support;

mod announce;
mod app_emoji;
mod as_bots_write;
mod audit_hidden;
mod audit_log;
mod bans;
mod bot_tokens;
mod channel_edit;
mod channel_rights;
mod clearing;
mod command_delivery;
mod commands;
mod coverage;
mod cut_off;
mod description;
mod emoji;
mod emoji_and_text;
mod etf;
mod expressions;
mod file_edits;
mod files;
mod forms;
mod gateway;
mod guild;
mod guild_edit;
mod hidden;
mod interactions;
mod invites;
mod kept_rights;
mod kept_rights_given;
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
mod place_events;
mod pointed_later;
mod pointed_pictures;
mod polls;
mod private_answers;
mod private_files;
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
mod webhook_rights;
mod webhooks;
mod world;
