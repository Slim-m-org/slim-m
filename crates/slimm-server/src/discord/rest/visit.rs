// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A request that proves itself with an interaction's token instead of the bot's.

use axum::extract::{FromRequestParts, RawPathParams};
use axum::http::request::Parts;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::limits::Bill;
use crate::discord::Discord;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::ids::Ids;
use crate::discord::interactions::Pass;
use crate::discord::interactions::answer::Answering;
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::posting::Bot;
use crate::discord::view::View;
use crate::ids::InteractionId;
use crate::store::{Interaction, InteractionKind};

/// The bot an interaction was sent to, answering it.
pub(super) struct Visit {
    pub(super) discord: Discord,
    pub(super) native: Native,
    pub(super) view: View,
    pub(super) interaction: Interaction,
}

impl FromRequestParts<Discord> for Visit {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        let path = RawPathParams::from_request_parts(parts, discord).await;
        let path = path.map_err(|_| Fault::Code(error::NOT_FOUND))?;
        let part = |wanted| path.iter().find(|(name, _)| *name == wanted);
        let token = part("token").map_or("", |(_, token)| token);
        let store = &discord.app.store;
        let pass = Pass::read(&store.discord_key().await?, token);
        // Not one of ours: it would be a webhook's, which has nothing here yet.
        let pass = pass.ok_or_else(|| discord.refuse(parts, error::UNKNOWN_WEBHOOK))?;
        discord.admit_answer(&pass)?;
        if let Some((_, app)) = part("app")
            && Snowflake::parse(app) != Some(Ids(store).user(pass.bot).await?)
        {
            return Err(error::UNKNOWN_WEBHOOK.into());
        }
        let asked = discord.app.hub.suggestions();
        let interaction = match asked.asked(InteractionId(pass.wire_id)) {
            Some(question) => Some(question),
            None => store.interaction_at(pass.wire_id).await?,
        };
        let interaction = interaction.filter(|found| Pass::of(found) == pass);
        let interaction = interaction.or_unknown(error::UNKNOWN_INTERACTION)?;
        let ctx = store.live_bot_session(interaction.bot_id).await?;
        let ctx = ctx.or_unknown(error::INVALID_WEBHOOK_TOKEN)?;
        let bill = parts.extensions.get::<Bill>().cloned().unwrap_or_default();
        let _ = bill.account.set(ctx.user_id);
        let native = Native::new(discord.native.clone(), ctx, bill.meter);
        Ok(Self {
            view: View::new(discord.clone(), &native, Origin::of(&parts.headers)),
            discord: discord.clone(),
            native,
            interaction,
        })
    }
}

impl Visit {
    /// Whether the bot is only asked for suggestions.
    pub(super) fn is_question(&self) -> bool {
        self.interaction.kind == InteractionKind::Autocomplete
    }

    pub(super) fn answering(&self) -> Answering<'_> {
        Answering {
            bot: Bot {
                native: &self.native,
                view: &self.view,
            },
            interaction: &self.interaction,
        }
    }
}
