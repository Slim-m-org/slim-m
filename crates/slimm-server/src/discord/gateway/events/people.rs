// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Members, presence, typing and who is in a call.

use serde_json::{Value, json};
use slimm_discord::user::OwnUser;

use super::Told;
use crate::discord::view::View;
use crate::ids::{ChannelId, UserId};
use crate::store::now_ms;

pub(super) async fn typing(
    view: &View,
    channel: ChannelId,
    user: UserId,
) -> anyhow::Result<Vec<Told>> {
    let mut data = json!({
        "channel_id": view.ids().channel(channel).await?,
        "user_id": view.ids().user(user).await?,
        "timestamp": now_ms() / 1000,
    });
    let guild = view.guild_of(channel.0).await?;
    if guild.is_some()
        && let Some(member) = view.member(user).await?
    {
        data["member"] = serde_json::to_value(member)?;
    }
    Ok(vec![Told::new("TYPING_START", data).within(guild)])
}

/// `frame` is the native one, which already is what this bot may know.
pub(super) async fn presence(view: &View, user: UserId, frame: Value) -> anyhow::Result<Vec<Told>> {
    if view.member(user).await?.is_none() {
        return Ok(Vec::new());
    }
    let data = view.presence(user, &frame).await?;
    let guild = view.guild_id().await?;
    Ok(vec![Told::new("PRESENCE_UPDATE", data).within(Some(guild))])
}

pub(super) async fn joined(view: &View, user: UserId) -> anyhow::Result<Vec<Told>> {
    let Some(member) = view.member(user).await? else {
        return Ok(Vec::new());
    };
    let guild = view.guild_id().await?;
    let data = serde_json::to_value(member)?;
    Ok(vec![
        Told::new("GUILD_MEMBER_ADD", data).within(Some(guild)),
    ])
}

pub(super) async fn left(view: &View, user: UserId) -> anyhow::Result<Vec<Told>> {
    let guild = view.guild_id().await?;
    let data = json!({"user": view.user_or_gone(user).await?});
    Ok(vec![
        Told::new("GUILD_MEMBER_REMOVE", data).within(Some(guild)),
    ])
}

pub(super) async fn changed(view: &View, user: UserId) -> anyhow::Result<Vec<Told>> {
    let Some(member) = view.member(user).await? else {
        return Ok(Vec::new());
    };
    let guild = view.guild_id().await?;
    let mut told = Vec::new();
    if user == view.bot()
        && let Some(own) = member.user.clone()
    {
        told.push(Told::new(
            "USER_UPDATE",
            serde_json::to_value(OwnUser::from(own))?,
        ));
    }
    let data = serde_json::to_value(member)?;
    told.push(Told::new("GUILD_MEMBER_UPDATE", data).within(Some(guild)));
    Ok(told)
}

/// `channel` is `None` for someone who left. Somebody who changed calls left one too, and is
/// told as where they are now, because Discord has only one call for each.
pub(super) async fn voice(
    view: &View,
    channel: Option<ChannelId>,
    user: UserId,
) -> anyhow::Result<Vec<Told>> {
    let channel = match channel {
        Some(channel) => Some(channel),
        None => view.call_of(user).await?,
    };
    let data = view.voice_state(user, channel).await?;
    let guild = view.guild_id().await?;
    Ok(vec![
        Told::new("VOICE_STATE_UPDATE", data).within(Some(guild)),
    ])
}

/// A moderator muted or deafened them, which a member carries in and out of calls.
pub(super) async fn silenced(view: &View, user: UserId) -> anyhow::Result<Vec<Told>> {
    let mut told = changed(view, user).await?;
    if let Some(channel) = view.call_of(user).await? {
        told.extend(voice(view, Some(channel), user).await?);
    }
    Ok(told)
}
