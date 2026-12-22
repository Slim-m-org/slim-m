// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a channel's number stands for: Discord counts categories among the channels.

use slimm_discord::channel::Channel as WireChannel;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::Caller;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::view::View;
use crate::store::{Channel, ChannelCategory, DM_CHANNEL_KIND};

pub(super) enum Spot {
    Category(ChannelCategory),
    Channel(Channel),
    Thread(Channel),
    Private(Channel),
}

impl Spot {
    /// Only one the bot is shown.
    pub(super) async fn at(caller: &Caller, id: Snowflake) -> Answer<Self> {
        if let Some(category) = caller.view.category_at(id).await? {
            return Ok(Self::Category(category));
        }
        let channel = caller.channel(id).await?;
        Ok(match channel.kind == DM_CHANNEL_KIND {
            true => Self::Private(channel),
            false if caller.view.is_thread(&channel).await? => Self::Thread(channel),
            false => Self::Channel(channel),
        })
    }

    /// A thread is seen by who sees its channel, and a private conversation by who is in it.
    pub(super) fn with_overwrites(self) -> Answer<Self> {
        match self {
            Self::Thread(_) | Self::Private(_) => Err(error::WRONG_CHANNEL_TYPE.into()),
            spot => Ok(spot),
        }
    }

    /// The native address of the whole thing.
    pub(super) fn address(&self) -> String {
        match self {
            Self::Category(category) => format!("/categories/{}", category.id),
            Self::Channel(channel) | Self::Thread(channel) | Self::Private(channel) => {
                format!("/channels/{}", channel.id)
            }
        }
    }

    pub(super) fn overwrites(&self) -> String {
        format!("{}/overwrites", self.address())
    }

    pub(super) async fn show(&self, view: &View) -> Answer<WireChannel> {
        Ok(match self {
            Self::Category(category) => view.category(category).await?,
            Self::Channel(channel) | Self::Thread(channel) | Self::Private(channel) => {
                view.channel(channel).await?
            }
        })
    }

    /// The same as it is now, after the bot changed it.
    pub(super) async fn show_now(&self, caller: &Caller) -> Answer<WireChannel> {
        let view = caller.look_again();
        let now = match self {
            Self::Category(category) => {
                let found = view.store().category(category.id).await?;
                Self::Category(found.or_unknown(error::UNKNOWN_CHANNEL)?)
            }
            Self::Channel(channel) | Self::Thread(channel) | Self::Private(channel) => {
                let found = view.store().channel(channel.id).await?;
                Self::Channel(found.or_unknown(error::UNKNOWN_CHANNEL)?)
            }
        };
        now.show(&view).await
    }
}
