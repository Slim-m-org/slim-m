// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The private half of a bot's answers in [`crate::hub::Event`], split out so the hub enum stays readable.

use std::sync::Arc;

use crate::ephemeral::EphemeralMessage;
use crate::ids::{ChannelId, MessageId, UserId};

/// What one member alone learns of a bot; wrapped by [`crate::hub::Event::BotReply`].
#[derive(Debug, Clone)]
pub enum BotReply {
    /// A bot answered a member privately.
    ///
    /// Private to `recipient_id`: `http::ws::authorization` delivers it only to
    /// that account's own connections, and only while it can still view the
    /// channel. It has no `seq` and is never stored, so it can leave no gap in a
    /// channel's ordering and cannot appear in a page, a search or a `/sync`.
    EphemeralMessage {
        recipient_id: UserId,
        message: Arc<EphemeralMessage>,
    },
    /// A message `author_id` just sent was a command and went to its bot instead.
    ///
    /// Private to the author, whose clients drop it like a deleted one. It has no op
    /// number, since nobody else ever learns that it existed.
    CommandTaken {
        author_id: UserId,
        channel_id: ChannelId,
        message_id: MessageId,
    },
    /// The bot opened a form for a click. Private to the clicker, whose client
    /// shows it.
    InteractionForm {
        interaction: Arc<crate::store::Interaction>,
        form: Arc<crate::components::form::Form>,
    },
    /// The bot answered a click. Private to the clicker, so the pressed
    /// button can leave its pending state.
    InteractionAnswered {
        interaction: Arc<crate::store::Interaction>,
    },
}
