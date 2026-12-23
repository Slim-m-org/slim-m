// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A request that proves itself with a webhook's token.
//!
//! A bot's own webhook acts as that bot, within the bot's own rights, in its one channel. The
//! token of a webhook a person made only posts, as decision 0030 has it.

use axum::extract::{FromRequestParts, RawPathParams};
use axum::http::request::Parts;
use slimm_discord::error;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::webhook::{TYPE_INCOMING, Webhook as WireWebhook};

use super::limits::Bill;
use super::visit::Visit;
use crate::discord::Discord;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::ids::Ids;
use crate::discord::interactions::Pass;
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::posting::Bot;
use crate::discord::view::{View, picture_hash};
use crate::http::in_process::Payer;
use crate::ids::WebhookId;
use crate::ratelimit::Class;
use crate::store::WebhookContext;

/// Whose token an address of the form `/webhooks/{id}/{token}` carries.
pub(super) enum Holder {
    Visit(Box<Visit>),
    Hook(Box<Hook>),
    Plain(Box<PlainHook>),
}

/// A webhook a bot made, and the bot.
pub(super) struct Hook {
    pub(super) discord: Discord,
    pub(super) native: Native,
    pub(super) view: View,
    pub(super) webhook: WebhookContext,
    pub(super) token: String,
}

/// A webhook a person made: nobody is behind it who could read anything.
pub(super) struct PlainHook {
    pub(super) discord: Discord,
    pub(super) webhook: WebhookContext,
    pub(super) token: String,
    /// Whose request it is, for the native route's own limits.
    pub(super) parts: Parts,
}

impl Holder {
    /// The bot's webhook, for what the token of any other does not allow.
    pub(super) fn hook(self) -> Answer<Box<Hook>> {
        match self {
            Self::Hook(hook) => Ok(hook),
            Self::Plain(_) => Err(error::MISSING_PERMISSIONS.into()),
            Self::Visit(_) => Err(error::UNKNOWN_WEBHOOK.into()),
        }
    }
}

impl FromRequestParts<Discord> for Holder {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        let path = RawPathParams::from_request_parts(parts, discord).await;
        let path = path.map_err(|_| Fault::Code(error::NOT_FOUND))?;
        let part = |wanted| {
            let found = path.iter().find(|(name, _)| *name == wanted);
            found.map_or("", |(_, value)| value).to_owned()
        };
        let (id, token) = (part("app"), part("token"));
        let store = &discord.app.store;
        if Pass::read(&store.discord_key().await?, &token).is_some() {
            let visit = Visit::from_request_parts(parts, discord).await?;
            return Ok(Self::Visit(Box::new(visit)));
        }
        discord.refuse_guesser(parts)?;
        // One answer for a wrong number and a wrong token, so that nobody learns which it was.
        let unknown = || discord.refuse(parts, error::UNKNOWN_WEBHOOK);
        let id = match Snowflake::parse(&id) {
            Some(id) => Ids(store).find(Kind::Webhook, id).await?,
            None => None,
        };
        let id = WebhookId(id.ok_or_else(unknown)?);
        let webhook = store.authenticate_webhook(id, &token).await?;
        let webhook = webhook.ok_or_else(unknown)?;
        // The bot it posts as goes on with its own.
        let payer = Payer::Webhook(id, webhook.bot);
        discord.charge(payer, Class::BotAnswer)?;
        let Some(bot) = webhook.bot else {
            return Ok(Self::Plain(Box::new(PlainHook {
                discord: discord.clone(),
                webhook,
                token,
                parts: parts.clone(),
            })));
        };
        let ctx = store.live_bot_session(bot).await?;
        let ctx = ctx.or_unknown(error::UNKNOWN_WEBHOOK)?;
        let bill = parts.extensions.get::<Bill>().cloned().unwrap_or_default();
        let _ = bill.payer.set(payer);
        let native = Native::new(discord.native.clone(), ctx, bill.meter).paid_by(payer);
        Ok(Self::Hook(Box::new(Hook {
            view: View::new(discord.clone(), &native, Origin::of(&parts.headers)),
            discord: discord.clone(),
            native,
            webhook,
            token,
        })))
    }
}

impl Hook {
    pub(super) fn bot(&self) -> Bot<'_> {
        Bot {
            native: &self.native,
            view: &self.view,
        }
    }
}

/// Since when a webhook has the picture it has.
pub(super) async fn own_picture(
    discord: &Discord,
    webhook: &WebhookContext,
) -> anyhow::Result<Option<i64>> {
    let account = discord.app.store.user_profile(webhook.principal_id).await?;
    Ok(account.and_then(|account| account.avatar_updated_at))
}

/// The webhook as its own token shows it: without the person who made it.
pub(super) async fn described(
    discord: &Discord,
    webhook: &WebhookContext,
    token: &str,
) -> Answer<WireWebhook> {
    let store = &discord.app.store;
    let (ids, account) = (Ids(store), webhook.principal_id);
    let key = store.discord_key().await?;
    let picture = own_picture(discord, webhook).await?;
    Ok(WireWebhook {
        avatar: picture.map(|at| picture_hash(&key, "avatar", account.0, at)),
        id: ids.out(Kind::Webhook, webhook.id.0).await?,
        kind: TYPE_INCOMING,
        guild_id: Some(ids.guild().await?),
        channel_id: Some(ids.channel(webhook.channel_id).await?),
        name: Some(webhook.label.clone()),
        application_id: match webhook.bot {
            Some(bot) => Some(ids.user(bot).await?),
            None => None,
        },
        token: Some(token.to_owned()),
        ..WireWebhook::default()
    })
}
