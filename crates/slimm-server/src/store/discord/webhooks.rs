// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Webhooks a bot made through the Discord-compatible API.
//!
//! Discord shows a bot the token of its own webhook again and again, and here only the hash of a
//! token is stored. So these tokens are made from the server's key, the webhook and the bot, and
//! made again when they are shown. One an administrator replaced is random and never matches.

use std::collections::HashMap;

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use sha2::Sha256;

use crate::auth::hash_secret;
use crate::ids::{ChannelId, UserId, WebhookId};
use crate::store::{NewWebhook, Store};

/// What a good token leads to.
#[derive(Debug, Clone)]
pub struct WebhookHolder {
    pub id: WebhookId,
    pub channel_id: ChannelId,
    pub label: String,
    /// The bot the token was made for, and whom the webhook posts as. `None` for a webhook a
    /// person made, which posts text and embeds and nothing else (decision 0030).
    pub bot: Option<UserId>,
}

fn token_for(key: &[u8; 32], id: WebhookId, bot: UserId) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"webhook");
    mac.update(id.0.as_bytes());
    mac.update(bot.0.as_bytes());
    URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes())
}

impl Store {
    pub async fn create_bot_webhook(
        &self,
        channel_id: ChannelId,
        label: &str,
        bot: UserId,
    ) -> anyhow::Result<NewWebhook> {
        let id = WebhookId::generate();
        let token = token_for(&self.discord_key().await?, id, bot);
        self.mint_webhook((id, token), channel_id, label, bot).await
    }

    /// The tokens this bot was given, for as long as they are good.
    pub async fn bot_webhook_tokens(
        &self,
        bot: UserId,
    ) -> anyhow::Result<HashMap<WebhookId, String>> {
        let key = self.discord_key().await?;
        let rows: Vec<(WebhookId, String)> =
            sqlx::query_as("SELECT id, token_hash FROM webhooks WHERE token_issued_by = ?")
                .bind(bot)
                .fetch_all(&self.pool)
                .await?;
        let own = rows.into_iter().filter_map(|(id, stored)| {
            let token = token_for(&key, id, bot);
            (hash_secret(&token) == stored).then_some((id, token))
        });
        Ok(own.collect())
    }

    /// The webhook this token is good for now.
    pub async fn webhook_holder(
        &self,
        id: WebhookId,
        token: &str,
    ) -> anyhow::Result<Option<WebhookHolder>> {
        let Some(context) = self.authenticate_webhook(id, token).await? else {
            return Ok(None);
        };
        let row: Option<(String, Option<UserId>)> =
            sqlx::query_as("SELECT label, token_issued_by FROM webhooks WHERE id = ?")
                .bind(id)
                .fetch_optional(&self.pool)
                .await?;
        let Some((label, issued_by)) = row else {
            return Ok(None);
        };
        let key = self.discord_key().await?;
        Ok(Some(WebhookHolder {
            id,
            channel_id: context.channel_id,
            label,
            // The token was compared by its hash already, so this comparison tells no one anything.
            bot: issued_by.filter(|bot| token_for(&key, id, *bot) == token),
        }))
    }
}
