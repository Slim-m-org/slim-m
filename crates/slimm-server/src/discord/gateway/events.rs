// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Native events as Discord's. What a bot may see was decided before, by the native filter.

use std::collections::BTreeMap;

use serde_json::{Value, json};
use slimm_discord::channel::Channel;
use slimm_discord::ids::Snowflake;

use super::session::Session;
use crate::discord::view::View;
use crate::http::ws::bridge::{EventFilter, Shown};
use crate::hub::{Event, RoleChange};
use crate::ids::UserId;

mod bans;
mod messages;
mod people;
mod places;

/// Whether the session may go on.
pub(super) enum Outcome {
    Go,
    /// It would miss something for good.
    Restart,
}

/// What a session has to remember between two events.
#[derive(Default)]
pub(super) struct Translator {
    filter: EventFilter,
    /// Every channel, category and thread the bot was last told of.
    channels: BTreeMap<Snowflake, Channel>,
}

/// One of Discord's events. Every one is about the server unless `private` says otherwise.
struct Told {
    name: &'static str,
    data: Value,
    private: bool,
}

impl Told {
    fn new(name: &'static str, data: Value) -> Self {
        Self {
            name,
            data,
            private: false,
        }
    }

    /// Puts the server's number in, or marks the event as a private conversation's.
    fn within(mut self, guild: Option<Snowflake>) -> Self {
        match guild {
            Some(guild) => self.data["guild_id"] = json!(guild),
            None => self.private = true,
        }
        self
    }
}

impl Translator {
    pub(super) fn remember(&mut self, channels: &[Channel], threads: &[Channel]) {
        let all = channels.iter().chain(threads);
        self.channels = all.map(|one| (one.id, one.clone())).collect();
    }
}

impl Session {
    pub(super) async fn translate(&mut self, event: Event) -> anyhow::Result<Outcome> {
        let (app, ctx) = (self.discord.app.clone(), self.native.ctx().clone());
        let shown = self.translator.filter.show(&app, &ctx, event.clone()).await;
        let view = self.view();
        let told = match shown {
            Shown::Frame(frame) => {
                if self.is_own_removal(&event) {
                    let guild = json!({"id": view.guild_id().await?, "unavailable": false});
                    self.tell("GUILD_DELETE", guild, false)?;
                    return Ok(Outcome::Go);
                }
                self.told(&view, &event, frame).await?
            }
            // A channel can also go out of sight, of which the native filter says nothing.
            Shown::Nothing if moves_channels(&event) => self.channel_changes(&view).await?,
            Shown::Nothing => return Ok(Outcome::Go),
            Shown::Unknown => return Ok(Outcome::Restart),
        };
        for one in told {
            self.tell(one.name, one.data, one.private)?;
        }
        Ok(Outcome::Go)
    }

    fn is_own_removal(&self, event: &Event) -> bool {
        let own = self.native.ctx().user_id;
        matches!(event, Event::MemberRemoved { user_id, .. } if *user_id == own)
    }

    async fn told(
        &mut self,
        view: &View,
        event: &Event,
        frame: Value,
    ) -> anyhow::Result<Vec<Told>> {
        let mut told = match event {
            Event::Message(message) => messages::told(self, view, message, frame).await?,
            Event::InteractionCreated {
                interaction, input, ..
            } => {
                let payload = crate::discord::interactions::payload(view, interaction, input);
                let payload = payload.await?.map(serde_json::to_value).transpose()?;
                let told = payload.into_iter().map(|data| Told {
                    private: data["guild_id"].is_null(),
                    ..Told::new("INTERACTION_CREATE", data)
                });
                told.collect()
            }
            Event::TypingStarted {
                channel_id,
                user_id,
            } => people::typing(view, *channel_id, *user_id).await?,
            Event::PresenceChanged(change) => people::presence(view, change.user_id, frame).await?,
            Event::MemberJoined(id) => people::joined(view, *id).await?,
            Event::MemberRestored(id) => {
                let mut told = bans::lifted(view, *id).await?;
                told.extend(people::joined(view, *id).await?);
                told
            }
            Event::MemberRemoved { user_id, .. } => {
                let mut told = bans::given(view, *user_id).await?;
                told.extend(people::left(view, *user_id).await?);
                told
            }
            Event::ProfileChanged(id)
            | Event::MemberTimeoutChanged { user_id: id, .. }
            | Event::MemberRoleChanged { user_id: id, .. } => people::changed(view, *id).await?,
            Event::VoiceSilenceChanged { user_id, .. } => people::silenced(view, *user_id).await?,
            Event::VoiceParticipantJoined {
                channel_id,
                user_id,
            } => people::voice(view, Some(*channel_id), *user_id).await?,
            Event::VoiceParticipantLeft { user_id, .. } => {
                people::voice(view, None, *user_id).await?
            }
            Event::RoleChanged { role_id, change } => {
                let created = matches!(change.as_deref(), Some(RoleChange::Created(_)));
                places::role(view, *role_id, created).await?
            }
            Event::OwnerChanged(_) | Event::SpaceSettingsChanged => {
                vec![Told::new(
                    "GUILD_UPDATE",
                    serde_json::to_value(view.guild().await?)?,
                )]
            }
            _ => Vec::new(),
        };
        if moves_channels(event) {
            told.extend(self.channel_changes(view).await?);
        }
        Ok(told)
    }

    /// Whether `user` is this bot.
    fn is_own(&self, user: UserId) -> bool {
        self.native.ctx().user_id == user
    }
}

/// Events after which the bot may see other channels, or the same ones changed.
fn moves_channels(event: &Event) -> bool {
    matches!(
        event,
        Event::RoleChanged { .. }
            | Event::MemberRoleChanged { .. }
            | Event::OwnerChanged(_)
            | Event::OverwriteChanged { .. }
            | Event::ChannelCreated(..)
            | Event::ChannelUpdated(..)
            | Event::ChannelDeleted { .. }
            | Event::CategoryChanged
    )
}
