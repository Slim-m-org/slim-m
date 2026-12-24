// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's ids, wire objects and rules, with no database and no network.
//!
//! One file per kind of object. The structs read what Discord sends (missing
//! fields take their default) and write what Discord's description requires.

pub mod attachment;
pub mod audit;
pub mod channel;
pub mod command;
pub mod component;
pub mod embed;
pub mod emoji;
pub mod error;
pub mod etf;
pub mod gateway;
pub mod guild;
pub mod ids;
pub mod inbound;
pub mod inbound_cards;
pub mod inbound_space;
pub mod inbound_text;
pub mod interaction;
pub mod invite;
pub mod loose;
pub mod member;
pub mod message;
pub mod people_out;
pub mod permissions;
pub mod poll;
pub mod reach;
pub mod role;
pub mod text;
pub mod time;
pub mod token;
pub mod user;
pub mod webhook;
