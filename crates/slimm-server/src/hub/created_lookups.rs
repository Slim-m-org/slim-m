// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every subscriber's `message.created` frame reads from the store,
//! resolved once per published message instead of once per connection.

use std::collections::HashSet;

use tokio::sync::OnceCell;

use crate::components::layout::Piece;
use crate::http::webhook_pictures;
use crate::ids::{MessageId, UserId};
use crate::store::{CommandCause, Store};

/// Shared by every clone of one `MessageEvent::Created`, so the first
/// connection to build a frame pays the two lookups and the rest reuse them.
#[derive(Debug, Default)]
pub struct CreatedLookups(OnceCell<CreatedFacts>, OnceCell<bool>);

/// The per-message facts a frame needs: who it mentions, and a webhook post's
/// display label and picture, the module that posted it, the member a bot re-posts, a bot's layout
/// and the command it answers. All are written with the message, before it is published.
#[derive(Debug)]
pub struct CreatedFacts {
    pub mentioned: HashSet<UserId>,
    pub webhook_username: Option<String>,
    pub webhook_picture: Option<String>,
    pub module_origin: Option<crate::store::ModuleOrigin>,
    pub repost_author: Option<UserId>,
    pub layout: Option<Vec<Piece>>,
    pub command: Option<CommandCause>,
}

impl CreatedLookups {
    /// For a new message whose previews were hidden, or not, as it was sent.
    pub fn of_new(previews_removed: bool) -> Self {
        Self(OnceCell::new(), OnceCell::new_with(Some(previews_removed)))
    }

    /// Whether the message was sent without previews; no lookup, as only a send can say so.
    pub fn sent_without_previews(&self) -> bool {
        self.1.get().copied().unwrap_or_default()
    }

    /// The facts for `message_id`, loading them on first use. A failed load
    /// leaves the cell empty, so the next connection tries again.
    pub async fn get(&self, store: &Store, message_id: MessageId) -> anyhow::Result<&CreatedFacts> {
        self.0
            .get_or_try_init(|| async {
                Ok(CreatedFacts {
                    mentioned: store.mentioned_user_ids(message_id).await?,
                    webhook_username: store.webhook_message_username(message_id).await?,
                    webhook_picture: webhook_pictures::of_one(store, message_id).await?,
                    module_origin: store.module_origin(message_id).await?,
                    repost_author: store.repost_author(message_id).await?,
                    layout: store.layout_of_message(message_id).await?,
                    command: store
                        .command_causes_for_messages(&[message_id])
                        .await?
                        .remove(&message_id),
                })
            })
            .await
    }

    /// Whether the message's link previews were removed; only an edit frame asks.
    pub async fn previews_removed(
        &self,
        store: &Store,
        message_id: MessageId,
    ) -> anyhow::Result<bool> {
        self.1
            .get_or_try_init(|| store.link_previews_suppressed(message_id))
            .await
            .copied()
    }
}
