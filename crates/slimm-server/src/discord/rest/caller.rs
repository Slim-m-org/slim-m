// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is asking, and the ids in an address, with Discord's errors for both.

use axum::extract::{FromRequestParts, Path, Query};
use axum::http::header::AUTHORIZATION;
use axum::http::request::Parts;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Deserializer};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;

use super::limits::Bill;
use crate::discord::Discord;
use crate::discord::fault::{Answer, Fault};
use crate::discord::native::Native;
use crate::discord::origin::Origin;
use crate::discord::posting::Bot;
use crate::discord::view::View;
use crate::ids::{ChannelId, MessageId};
use crate::ratelimit::Class;
use crate::store::Channel;

/// A bot, signed in with its slim-m token.
pub(super) struct Caller {
    pub(super) discord: Discord,
    pub(super) native: Native,
    pub(super) view: View,
}

impl FromRequestParts<Discord> for Caller {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        let header = parts
            .headers
            .get(AUTHORIZATION)
            .and_then(|value| value.to_str().ok());
        let token = header
            .and_then(|header| header.strip_prefix("Bot "))
            .map(str::trim);
        let token = token.ok_or(Fault::Code(error::UNAUTHORIZED))?;
        let ctx = discord.app.store.authenticate_bot(token).await?;
        // A connector acts for a person within limits this API knows nothing about.
        let ctx = ctx.filter(|ctx| ctx.connector.is_none());
        let ctx = ctx.ok_or(Fault::Code(error::UNAUTHORIZED))?;
        let bill = parts.extensions.get::<Bill>().cloned().unwrap_or_default();
        let _ = bill.account.set(ctx.user_id);
        let native = Native::new(discord.native.clone(), ctx, bill.meter);
        let origin = Origin::of(&parts.headers);
        Ok(Self {
            view: View::new(discord.clone(), &native, origin),
            discord: discord.clone(),
            native,
        })
    }
}

impl Caller {
    pub(super) fn bot(&self) -> Bot<'_> {
        Bot {
            native: &self.native,
            view: &self.view,
        }
    }

    /// Pays for an answer that comes from no native route.
    pub(super) fn charge(&self, class: Class) -> Answer<()> {
        self.native.charge(&self.discord.app, class)
    }

    /// Refuses any other server's number.
    pub(super) async fn guild(&self, id: Snowflake) -> Answer<()> {
        match self.view.guild_id().await? == id {
            true => Ok(()),
            false => Err(error::UNKNOWN_GUILD.into()),
        }
    }

    /// A channel the bot sees. A hidden one and one that never existed get the same answer,
    /// as natively, so a bot cannot find out what it is not shown.
    pub(super) async fn channel(&self, id: Snowflake) -> Answer<Channel> {
        let found = self.view.ids().find_channel(id).await?;
        let Some(found) = found else {
            return Err(error::MISSING_ACCESS.into());
        };
        let channel = self.view.store().channel(found).await?;
        if let Some(channel) = channel
            && self.view.sees(channel.id).await?
        {
            return Ok(channel);
        }
        let bot = self.view.bot();
        match self
            .view
            .store()
            .viewed_channel_before_delete(bot, found)
            .await?
        {
            true => Err(error::UNKNOWN_CHANNEL.into()),
            false => Err(error::MISSING_ACCESS.into()),
        }
    }

    pub(super) async fn message(&self, id: Snowflake) -> Answer<MessageId> {
        let found = self.view.ids().find_message(id).await?;
        found.ok_or(Fault::Code(error::UNKNOWN_MESSAGE))
    }

    /// Both ids of a message's address.
    pub(super) async fn place(
        &self,
        channel: Snowflake,
        message: Snowflake,
    ) -> Answer<(ChannelId, MessageId)> {
        Ok((
            self.channel(channel).await?.id,
            self.message(message).await?,
        ))
    }
}

/// The ids in an address.
pub(super) struct At<T>(pub(super) T);

impl<T: DeserializeOwned + Send> FromRequestParts<Discord> for At<T> {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        match Path::<T>::from_request_parts(parts, discord).await {
            Ok(Path(ids)) => Ok(Self(ids)),
            Err(_) => {
                let said = "Value is not snowflake.";
                Err(FieldErrors::one("id", "NUMBER_TYPE_COERCE", said).into())
            }
        }
    }
}

/// The query of an address.
pub(super) struct Ask<T>(pub(super) T);

impl<T: DeserializeOwned + Send> FromRequestParts<Discord> for Ask<T> {
    type Rejection = Fault;

    async fn from_request_parts(parts: &mut Parts, discord: &Discord) -> Answer<Self> {
        match Query::<T>::from_request_parts(parts, discord).await {
            Ok(Query(asked)) => Ok(Self(asked)),
            Err(wrong) => {
                Err(FieldErrors::one("", "BASE_TYPE_BAD_VALUE", wrong.body_text()).into())
            }
        }
    }
}

/// A switch in an address: discord.py writes `1` and `0`, others `true`, `True` and the like.
pub(super) fn switch<'de, D: Deserializer<'de>>(from: D) -> Result<bool, D::Error> {
    let said = String::deserialize(from)?;
    Ok(said == "1" || said.eq_ignore_ascii_case("true"))
}
