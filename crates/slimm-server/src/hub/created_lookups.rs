// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What every subscriber's `message.created` frame reads from the store,
//! resolved once per published message instead of once per connection.

use std::collections::HashSet;

use tokio::sync::OnceCell;

use crate::components::layout::Piece;
use crate::http::webhook_pictures;
use crate::ids::{MessageId, UserId};
use crate::store::{CommandCause, CopiedMention, OnDiscord, Store};

/// Shared by every clone of one `MessageEvent::Created`, so the first
/// connection to build a frame pays the two lookups and the rest reuse them.
#[derive(Debug, Default)]
pub struct CreatedLookups {
    facts: OnceCell<CreatedFacts>,
    previews_removed: OnceCell<bool>,
    /// Whoever sent it knows that nothing of [`CreatedFacts`] but mentions was stored with it.
    is_plain: bool,
    is_silent: bool,
}

/// The per-message facts a frame needs: who it mentions, and a webhook post's
/// display label and picture, the module that posted it, the member a bot re-posts, a bot's layout,
/// the command it answers, whom a copied one means and what the sync with Discord does with it. All are written with the message, before it
/// is published.
#[derive(Debug, Default)]
pub struct CreatedFacts {
    pub mentioned: HashSet<UserId>,
    pub webhook_username: Option<String>,
    pub webhook_picture: Option<String>,
    pub module_origin: Option<crate::store::ModuleOrigin>,
    pub repost_author: Option<UserId>,
    pub layout: Option<Vec<Piece>>,
    pub command: Option<CommandCause>,
    pub copied_mentions: Vec<CopiedMention>,
    pub on_discord: OnDiscord,
}

impl CreatedLookups {
    /// For a new message whose previews were hidden, or not, as it was sent.
    pub fn of_new(previews_removed: bool) -> Self {
        Self {
            previews_removed: OnceCell::new_with(Some(previews_removed)),
            ..Self::default()
        }
    }

    /// [`Self::of_new`] for words alone, as most messages are: who they mention is all there is
    /// to look up. Never for a message that a webhook, a module or a bot's command brought.
    pub fn of_plain(previews_removed: bool) -> Self {
        Self {
            is_plain: true,
            ..Self::of_new(previews_removed)
        }
    }

    /// The same for a message that was sent to mention nobody, or was not.
    pub fn silenced(self, is_silent: bool) -> Self {
        Self { is_silent, ..self }
    }

    /// Whether the message was sent to mention nobody.
    pub fn is_silent(&self) -> bool {
        self.is_silent
    }

    /// Whether the message was sent without previews; no lookup, as only a send can say so.
    pub fn sent_without_previews(&self) -> bool {
        self.previews_removed.get().copied().unwrap_or_default()
    }

    /// The facts for `message_id`, loading them on first use. A failed load
    /// leaves the cell empty, so the next connection tries again.
    pub async fn get(&self, store: &Store, message_id: MessageId) -> anyhow::Result<&CreatedFacts> {
        self.facts
            .get_or_try_init(|| async {
                let mentioned = store.mentioned_user_ids(message_id).await?;
                if self.is_plain {
                    return Ok(CreatedFacts {
                        mentioned,
                        ..CreatedFacts::default()
                    });
                }
                let mut copied = store.mentions_in_messages(&[message_id]).await?;
                let mut facts = CreatedFacts {
                    mentioned,
                    copied_mentions: copied.remove(&message_id).unwrap_or_default(),
                    webhook_username: store.webhook_message_username(message_id).await?,
                    module_origin: store.module_origin(message_id).await?,
                    repost_author: store.repost_author(message_id).await?,
                    on_discord: store.message_on_discord(message_id).await?,
                    ..CreatedFacts::default()
                };
                if store.has_bot_marks().await? {
                    let mut commands = store.command_causes_for_messages(&[message_id]).await?;
                    facts.webhook_picture = webhook_pictures::of_one(store, message_id).await?;
                    facts.layout = store.layout_of_message(message_id).await?;
                    facts.command = commands.remove(&message_id);
                }
                Ok(facts)
            })
            .await
    }

    /// Whether the message's link previews were removed; only an edit frame asks.
    pub async fn previews_removed(
        &self,
        store: &Store,
        message_id: MessageId,
    ) -> anyhow::Result<bool> {
        self.previews_removed
            .get_or_try_init(|| store.link_previews_suppressed(message_id))
            .await
            .copied()
    }
}
