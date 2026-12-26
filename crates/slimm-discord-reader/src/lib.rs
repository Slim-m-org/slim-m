// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The reading side of a move: Discord's REST walk, files, gateway and limits
//! behind [`Source`]. It holds the bot's token, checks that the server's owner
//! agreed, and hands over plain JSON. Nothing here knows the store or the hub,
//! so it can run away from the Space it reads for.

mod command;
mod consent;
mod error;
mod fair;
mod files;
mod gateway;
mod http;
mod limits;
mod moving;
mod reader;
mod source;

pub use consent::{Agreement, Offer};
pub use error::{End, ReadError};
pub use files::{FileStream, Files};
pub use reader::{Bot, Config, OnStop, Reader, Token};
pub use source::{Cursor, Event, Source, ThreadPage};
