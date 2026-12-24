// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Webhooks a bot made through the Discord-compatible API.
//!
//! Discord shows a bot the token of its own webhook again and again, and here only the hash of a
//! token is stored. So these tokens are made from the server's key, the webhook and the bot, and
//! made again when they are shown. A new address is random, and nobody is shown it a second time.

use std::collections::HashMap;

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use hmac::{Hmac, Mac};
use sha2::Sha256;

use crate::auth::hash_secret;
use crate::ids::{ChannelId, UserId, WebhookId};
use crate::store::webhooks::{Mint, mint_webhook};
use crate::store::{NewWebhook, Store};

/// The most webhooks a channel may have for a bot to add one, Discord's own number. People are not
/// held to it.
pub const WEBHOOKS_PER_CHANNEL: i64 = 15;

fn token_for(key: &[u8; 32], id: WebhookId, bot: UserId) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"webhook");
    mac.update(id.0.as_bytes());
    mac.update(bot.0.as_bytes());
    URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes())
}

impl Store {
    /// `None` when the channel has [`WEBHOOKS_PER_CHANNEL`] already.
    pub async fn create_bot_webhook(
        &self,
        channel_id: ChannelId,
        label: &str,
        bot: UserId,
    ) -> anyhow::Result<Option<NewWebhook>> {
        let id = WebhookId::generate();
        let token = token_for(&self.discord_key().await?, id, bot);
        let mut tx = self.begin_write().await?;
        let held: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM webhooks WHERE channel_id = ?")
            .bind(channel_id)
            .fetch_one(&mut *tx)
            .await?;
        if held >= WEBHOOKS_PER_CHANNEL {
            return Ok(None);
        }
        let mint = Mint {
            id,
            token: &token,
            channel_id,
            label,
            created_by: bot,
            is_for_bot: true,
        };
        let webhook = mint_webhook(&mut tx, mint).await?;
        tx.commit().await?;
        Ok(Some(NewWebhook { webhook, token }))
    }

    /// The tokens this bot was given, for as long as they are good.
    pub async fn bot_webhook_tokens(
        &self,
        bot: UserId,
    ) -> anyhow::Result<HashMap<WebhookId, String>> {
        let key = self.discord_key().await?;
        let rows: Vec<(WebhookId, String)> = sqlx::query_as(
            "SELECT id, token_hash FROM webhooks WHERE created_by = ? AND is_for_bot",
        )
        .bind(bot)
        .fetch_all(&self.pool)
        .await?;
        let own = rows.into_iter().filter_map(|(id, stored)| {
            let token = token_for(&key, id, bot);
            (hash_secret(&token) == stored).then_some((id, token))
        });
        Ok(own.collect())
    }
}
