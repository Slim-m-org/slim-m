// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in which call, as a bot may know it.

use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use super::View;
use crate::ids::{ChannelId, UserId};
use crate::presence::Visibility;
use crate::store::VoiceSilence;

/// What the native roster says of one person in a call.
#[derive(Default, Deserialize)]
struct Heard {
    user_id: Uuid,
    #[serde(default)]
    is_muted: bool,
    #[serde(default)]
    is_deafened: bool,
    #[serde(default)]
    is_sharing_screen: bool,
    #[serde(default)]
    has_video: bool,
}

#[derive(Default, Deserialize)]
struct Roster {
    participants: Vec<Heard>,
}

impl View {
    /// What moderators withhold from this member in calls.
    pub(crate) async fn silence(&self, user: UserId) -> anyhow::Result<VoiceSilence> {
        let all = self
            .common
            .silences
            .get_or_try_init(|| self.store().voice_silences());
        Ok(all.await?.get(&user).copied().unwrap_or_default())
    }

    /// The call somebody is in, if the bot sees it and they do not hide.
    pub(crate) async fn call_of(&self, user: UserId) -> anyhow::Result<Option<ChannelId>> {
        let shown = self.store().presence_visibility(user).await?;
        if shown == Some(Visibility::Hidden) && user != self.bot() {
            return Ok(None);
        }
        let bridged = self.discord.calls.of(user).map(|call| call.channel);
        let present = self.discord.app.voice.live_state().channels_of(user);
        for channel in bridged.into_iter().chain(present) {
            let is_private = self.guild_of(channel.0).await?.is_none();
            if !is_private && self.sees(channel).await? {
                return Ok(Some(channel));
            }
        }
        Ok(None)
    }

    /// `channel` is `None` for someone who left.
    pub(crate) async fn voice_state(
        &self,
        user: UserId,
        channel: Option<ChannelId>,
    ) -> anyhow::Result<Value> {
        let bridged = self.discord.calls.of(user);
        let heard = match (
            channel,
            bridged.filter(|call| Some(call.channel) == channel),
        ) {
            (None, _) => Heard::default(),
            // What the bot last said, which the media server learns a little later.
            (Some(_), Some(call)) => {
                let (is_muted, is_deafened) = call.own_state();
                Heard {
                    is_muted,
                    is_deafened,
                    ..Heard::default()
                }
            }
            (Some(channel), None) => self.heard(user, channel).await,
        };
        self.state_of(user, channel, &heard).await
    }

    /// An unreachable media server leaves the small signs out, not the state.
    async fn heard(&self, user: UserId, channel: ChannelId) -> Heard {
        let path = format!("/channels/{channel}/voice/roster");
        let roster = self.native.get::<Roster>(&path).await.unwrap_or_default();
        let mut people = roster.participants.into_iter();
        people.find(|one| one.user_id == user.0).unwrap_or_default()
    }

    async fn state_of(
        &self,
        user: UserId,
        channel: Option<ChannelId>,
        heard: &Heard,
    ) -> anyhow::Result<Value> {
        let id = self.ids().user(user).await?;
        let silence = self.silence(user).await?;
        let channel = match channel {
            Some(channel) => Some(self.ids().channel(channel).await?),
            None => None,
        };
        // Only the bot itself learns its session. Of others it is told that they have one.
        let session = match self.discord.calls.of(user) {
            Some(call) if user == self.bot() => call.session.clone(),
            _ => id.to_string(),
        };
        let mut state = json!({
            "guild_id": self.guild_id().await?, "channel_id": channel,
            "user_id": id, "session_id": session,
            "deaf": silence.deafened, "mute": silence.muted,
            "self_deaf": heard.is_deafened, "self_mute": heard.is_muted,
            "self_video": heard.has_video, "self_stream": heard.is_sharing_screen,
            "suppress": false, "request_to_speak_timestamp": null,
        });
        if let Some(member) = self.member(user).await? {
            state["member"] = serde_json::to_value(member)?;
        }
        Ok(state)
    }

    /// Everybody in a call the bot sees, for the opening event, which leaves the server out.
    pub(crate) async fn voice_states(&self) -> anyhow::Result<Vec<Value>> {
        let mut states = Vec::new();
        for (user, _) in self.discord.app.voice.live_state().everyone_present() {
            let Some(channel) = self.call_of(user).await? else {
                continue;
            };
            let mut state = self.voice_state(user, Some(channel)).await?;
            if let Some(state) = state.as_object_mut() {
                state.remove("guild_id");
                state.remove("member");
            }
            states.push(state);
        }
        Ok(states)
    }
}
