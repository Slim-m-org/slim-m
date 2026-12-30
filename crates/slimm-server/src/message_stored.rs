// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What follows once a new message is stored, whoever or whatever wrote it: open clients are
//! told, those it reaches are woken and reply counts move. docs/internals.md has the table of
//! every way.

use std::sync::Arc;

use crate::components::ComponentRow;
use crate::hub::{CreatedLookups, Event, Hub, MessageEvent};
use crate::ids::UserId;
use crate::push::{PushSender, SentMessage};
use crate::store::{
    AppSurface, AttachmentSummary, CallRecord, CodeRunSummary, Embed, ForwardSummary, Message,
    Poll, Store,
};
use crate::thread_events::notify_reply;

/// What a new message is shown with besides its words; most have none of it.
#[derive(Default)]
pub(crate) struct Shown {
    pub attachments: Vec<AttachmentSummary>,
    pub forwarded: Option<ForwardSummary>,
    pub app_surface: Option<AppSurface>,
    pub code_run: Option<CodeRunSummary>,
    /// Without anybody's vote, as everybody gets the same one.
    pub poll: Option<Poll>,
    pub embeds: Vec<Embed>,
    pub call: Option<CallRecord>,
    pub components: Vec<ComponentRow>,
    pub lookups: CreatedLookups,
}

/// Whom a message reaches besides those who have its channel open.
pub(crate) struct Reach {
    pub author: UserId,
    /// Whose `MENTION_EVERYONE` decides how far mass mentions reach; see [`SentMessage`].
    pub mass_authority: Option<UserId>,
    /// The replied-to author a reply chose to ping.
    pub reply_ping: Option<UserId>,
    /// Members the text names in a way no reader could parse as a mention.
    pub named: Vec<UserId>,
    /// When set, nobody else ends up mentioned; it never adds anyone.
    pub only: Option<Vec<UserId>>,
}

impl Reach {
    /// Of something `author` wrote themselves.
    pub(crate) fn of(author: UserId) -> Self {
        Self {
            author,
            mass_authority: Some(author),
            reply_ping: None,
            named: Vec::new(),
            only: None,
        }
    }
}

/// Tells open clients of a new message, and nobody else. Only for one that wakes nobody by
/// design; everything read together with it must be stored by now.
pub(crate) fn show(hub: &Hub, message: Message, shown: Shown) {
    hub.publish(Event::Message(MessageEvent::Created {
        message: Arc::new(message),
        attachments: Arc::new(shown.attachments),
        forwarded: shown.forwarded.map(Arc::new),
        app_surface: shown.app_surface.map(Arc::new),
        code_run: shown.code_run.map(Arc::new),
        poll: shown.poll.map(Arc::new),
        embeds: Arc::new(shown.embeds),
        call: shown.call.map(Arc::new),
        components: Arc::new(shown.components),
        lookups: Arc::new(shown.lookups),
    }));
}

/// Tells everybody a new message reaches, once: never for a retry, which would show it twice and
/// wake people again. The push is only decided here and sent in the background.
pub(crate) async fn announce(
    (store, hub, push): (&Store, &Hub, &PushSender),
    message: Message,
    shown: Shown,
    reach: Reach,
) {
    let channel_id = message.channel_id;
    let sent = SentMessage {
        channel_id,
        author_id: reach.author,
        message_id: message.id,
        seq: message.seq,
        content: message.content.clone(),
        presence: hub.presence(),
        reply_ping: reach.reply_ping,
        mass_authority: reach.mass_authority,
        mention_only: reach.only,
    };
    show(hub, message, shown);
    push.notify_message(store.clone(), sent);
    notify_reply(store, hub, channel_id).await;
}
