// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Private answers as a sleeping server writes them down.

use std::sync::Arc;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::{Held, Kept, PrivateMessages};
use crate::components::ComponentRow;
use crate::components::layout::Piece;
use crate::ephemeral::{EphemeralLayout, EphemeralMessage};
use crate::http::link_preview::LinkPreviews;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{AttachmentSummary, Embed};

/// A [`Held`] without what is made again from the rest: the tokens of its pictures.
#[derive(Serialize, Deserialize)]
pub(crate) struct KeptAnswer {
    id: Uuid,
    channel: Uuid,
    author: Uuid,
    author_display_name: String,
    content: String,
    in_reply_to: Uuid,
    created_at: i64,
    attachments: Vec<AttachmentSummary>,
    embeds: Vec<Embed>,
    components: Vec<ComponentRow>,
    layout: Option<Vec<Piece>>,
    recipient: Uuid,
    expires_at: i64,
    extras: Option<String>,
    own_files: Vec<String>,
    files_at: i64,
    files_until: i64,
}

impl From<&Held> for KeptAnswer {
    fn from(held: &Held) -> Self {
        let message = &*held.message;
        Self {
            id: message.id.0,
            channel: message.channel_id.0,
            author: message.author_id.0,
            author_display_name: message.author_display_name.clone(),
            content: message.content.clone(),
            in_reply_to: message.in_reply_to_id.0,
            created_at: message.created_at,
            attachments: message.attachments.clone(),
            embeds: message.embeds.iter().map(|one| one.embed.clone()).collect(),
            components: message.components.clone(),
            layout: message.layout.as_ref().map(|layout| layout.pieces.clone()),
            recipient: held.recipient_id.0,
            expires_at: held.expires_at,
            extras: held.extras.clone(),
            own_files: held.own_files.clone(),
            files_at: held.files_kept.at,
            files_until: held.files_kept.until,
        }
    }
}

impl KeptAnswer {
    fn into_held(self, previews: &LinkPreviews) -> Held {
        let shown = |pieces: Vec<Piece>| EphemeralLayout {
            shown: crate::http::layout_dtos(previews, pieces.clone()),
            pieces,
        };
        let message = EphemeralMessage {
            id: MessageId(self.id),
            channel_id: ChannelId(self.channel),
            author_id: UserId(self.author),
            author_display_name: self.author_display_name,
            content: self.content,
            in_reply_to_id: MessageId(self.in_reply_to),
            created_at: self.created_at,
            attachments: self.attachments,
            embeds: crate::http::embeds::resolve_tokens(previews, self.embeds),
            components: self.components,
            layout: self.layout.map(shown),
        };
        Held {
            recipient_id: UserId(self.recipient),
            expires_at: self.expires_at,
            extras: self.extras,
            bytes: message.size(),
            message: Arc::new(message),
            own_files: self.own_files,
            files_kept: Kept {
                at: self.files_at,
                until: self.files_until,
            },
        }
    }
}

impl PrivateMessages {
    /// Every message that can still be used at `now`.
    pub(crate) fn kept(&self, now: i64) -> Vec<KeptAnswer> {
        let shelf = self.shelf();
        let live = shelf.held.values().filter(|held| held.expires_at > now);
        live.map(KeptAnswer::from).collect()
    }

    /// Holds them again. One that ran out meanwhile is swept like any other, and its files with it.
    pub(crate) fn put_back(&self, answers: Vec<KeptAnswer>, previews: &LinkPreviews) {
        let mut shelf = self.shelf();
        for answer in answers {
            shelf.put(answer.into_held(previews));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::components::INTERACTION_WINDOW_MS;
    use crate::store::now_ms;

    #[test]
    fn an_answer_is_the_same_after_a_sleep_and_ends_when_it_would_have() {
        let previews = LinkPreviews::disabled();
        let (person, id) = (UserId(Uuid::from_u128(9)), MessageId(Uuid::now_v7()));
        let embed = Embed {
            title: Some("Tea".to_owned()),
            ..Embed::default()
        };
        let pieces = vec![Piece::Text {
            content: "or coffee?".to_owned(),
        }];
        let message = EphemeralMessage {
            id,
            channel_id: ChannelId(Uuid::from_u128(1)),
            author_id: UserId(Uuid::from_u128(2)),
            author_display_name: "Kettle".to_owned(),
            content: "Which one?".to_owned(),
            in_reply_to_id: MessageId(Uuid::from_u128(3)),
            created_at: 4,
            attachments: Vec::new(),
            embeds: crate::http::embeds::resolve_tokens(&previews, vec![embed]),
            components: Vec::new(),
            layout: Some(EphemeralLayout {
                shown: crate::http::layout_dtos(&previews, pieces.clone()),
                pieces,
            }),
        };
        let before = PrivateMessages::default();
        let files = (vec!["a".to_owned()], now_ms() + 5);
        before.hold(person, Arc::new(message), files);
        before.set_extras(id, Some("{}".to_owned()));

        let written = serde_json::to_string(&before.kept(now_ms())).unwrap();
        let after = PrivateMessages::default();
        after.put_back(serde_json::from_str(&written).unwrap(), &previews);
        let (was, is) = (before.get(id).unwrap(), after.get(id).unwrap());
        assert_eq!(format!("{was:?}"), format!("{is:?}"));

        let later = now_ms() + INTERACTION_WINDOW_MS;
        assert!(before.kept(later).is_empty());
        assert_eq!(after.take_ended(later)[0].id, "a");
    }
}
