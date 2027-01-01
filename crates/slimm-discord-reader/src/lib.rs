// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Discord side of a move: REST walk, files, gateway and limits behind
//! [`Source`], and the calls a link writes with in [`Writer`]. It holds the bot's token, checks that the server's owner
//! agreed, and hands over plain JSON. Nothing here knows the store or the hub,
//! so it can run away from the Space it reads for.

mod command;
mod consent;
mod error;
mod fair;
mod files;
mod gate;
mod gateway;
mod http;
mod limits;
mod moving;
mod reader;
mod session;
mod shared;
mod source;
mod writer;

pub use consent::{Agreement, Offer};
pub use error::{End, ReadError};
pub use files::{FileStream, Files};
pub use gate::Gate;
pub use http::Upload;
pub use reader::{Bot, Config, OnStop, Reader, Token};
pub use session::{Heard, Line, Missed, Session};
pub use source::{Cursor, Event, Source, ThreadPage};
pub use writer::{Webhook, Writer};
