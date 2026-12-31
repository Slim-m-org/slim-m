// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Why something could not be read.

use std::fmt;
use std::time::Duration;

/// What ended the owner's agreement.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum End {
    /// The owner ran `/move stop`.
    Stopped,
    /// The bot was removed from the server.
    BotRemoved,
    /// The server belongs to somebody else now.
    OwnerChanged,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ReadError {
    /// Discord does not accept the bot's token.
    Token,
    /// The token works, but for another bot than the one that is meant.
    OtherBot,
    /// The bot may not read this.
    Forbidden,
    /// It is not there, or a file's address ran out.
    NotFound,
    /// The webhook does not work any more: it was deleted, or its address was changed.
    Webhook,
    /// Reading is over: nothing else will be answered.
    Ended(End),
    /// Discord refused the request itself.
    Refused { status: u16, code: u64 },
    /// The bot may not read the text of messages, so everything it gets is empty.
    NoContent,
    /// Too much was asked at once. Nothing more before this time is over.
    Busy(Duration),
    /// No answer after several tries; asking again later may work.
    Unavailable(String),
}

impl fmt::Display for End {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Stopped => "the owner of the Discord server stopped the copy",
            Self::BotRemoved => "the bot was removed from the Discord server",
            Self::OwnerChanged => "the Discord server has a new owner, who has not agreed",
        })
    }
}

impl fmt::Display for ReadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Token => f.write_str("Discord does not accept this bot token"),
            Self::OtherBot => f.write_str("that token belongs to another bot"),
            Self::Forbidden => f.write_str("the bot may not read this"),
            Self::NotFound => f.write_str("Discord does not have this any more"),
            Self::Webhook => f.write_str("the webhook on Discord does not work any more"),
            Self::Ended(end) => end.fmt(f),
            Self::NoContent => f.write_str("Message Content Intent is switched off for the bot in Discord's developer portal, so Discord sends messages without their text; switch it on and go on, nothing is lost"),
            Self::Refused { status, code } => {
                write!(f, "Discord refused with {status} (code {code})")
            }
            Self::Busy(wait) => write!(f, "Discord asks to wait {} seconds", wait.as_secs()),
            Self::Unavailable(why) => write!(f, "Discord did not answer: {why}"),
        }
    }
}

impl std::error::Error for ReadError {}
