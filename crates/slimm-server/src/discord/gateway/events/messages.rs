// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages, their reactions and pins.

use serde_json::{Value, json};
use slimm_discord::gateway::intent;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::message::Message as WireMessage;
use slimm_discord::time::iso;

use super::super::session::Session;
use super::Told;
use crate::discord::native::dto::Message;
use crate::discord::view::{ToldMessage, View};
use crate::hub::{MessageEvent, ReactionChange, ReactionMoved};
use crate::ids::{ChannelId, MessageId, UserId};

pub(super) async fn told(
    session: &mut Session,
    view: &View,
    event: &MessageEvent,
    mut frame: Value,
) -> anyhow::Result<Vec<Told>> {
    match event {
        MessageEvent::Created { .. } => {
            let message: Message = serde_json::from_value(frame["message"].take())?;
            let place = ChannelId(message.channel_id);
            let mut told = vec![whole(session, view, "MESSAGE_CREATE", message).await?];
            told.extend(session.taken_out(view, place).await?);
            Ok(told)
        }
        MessageEvent::Edited { message, .. } => {
            changed(session, view, message.channel_id, message.id).await
        }
        MessageEvent::ComponentsChanged {
            channel_id,
            message_id,
            ..
        }
        | MessageEvent::EmbedsChanged {
            channel_id,
            message_id,
            ..
        }
        | MessageEvent::AttachmentsChanged {
            channel_id,
            message_id,
            ..
        } => changed(session, view, *channel_id, *message_id).await,
        // A vote itself is told to nobody but its voter, so a bot hears of none.
        MessageEvent::PollVoted {
            channel_id,
            message_id,
            ended_at: Some(_),
            ..
        } => changed(session, view, *channel_id, *message_id).await,
        MessageEvent::Deleted {
            channel_id,
            message_id,
            batch,
            ..
        } => {
            let guild = view.guild_of(channel_id.0).await?;
            if let Some(batch) = batch {
                // The first stands for all of them.
                return match batch.first() == Some(message_id) {
                    true => Ok(vec![
                        together(view, *channel_id, batch).await?.within(guild),
                    ]),
                    false => Ok(Vec::new()),
                };
            }
            let (channel_id, id) = place(view, *channel_id, *message_id).await?;
            let data = json!({"id": id, "channel_id": channel_id});
            Ok(vec![Told::new("MESSAGE_DELETE", data).within(guild)])
        }
        MessageEvent::ReactionsChanged {
            channel_id,
            message_id,
            moved: Some(moved),
            ..
        } => match moved.as_ref() {
            ReactionChange::One(moved) => reaction(view, (*channel_id, *message_id), moved).await,
            ReactionChange::Cleared { emoji, .. } => {
                cleared(view, (*channel_id, *message_id), emoji.as_deref()).await
            }
        },
        MessageEvent::Pinned {
            channel_id,
            message_id,
            pinned_at,
            ..
        } => pins(session, view, (*channel_id, *message_id), Some(*pinned_at)).await,
        MessageEvent::Unpinned {
            channel_id,
            message_id,
        } => pins(session, view, (*channel_id, *message_id), None).await,
        MessageEvent::ThreadUpdated {
            thread_channel_id, ..
        } => session.thread(view, *thread_channel_id).await,
        _ => Ok(Vec::new()),
    }
}

async fn place(
    view: &View,
    channel: ChannelId,
    message: MessageId,
) -> anyhow::Result<(Snowflake, Snowflake)> {
    Ok((
        view.ids().channel(channel).await?,
        view.ids().message(message).await?,
    ))
}

/// Discord sends a changed message whole, so it is read again. One gone meanwhile is told
/// by its own event.
async fn changed(
    session: &Session,
    view: &View,
    channel: ChannelId,
    id: MessageId,
) -> anyhow::Result<Vec<Told>> {
    match view.read_changed(channel.0, id.0).await? {
        Some(message) => Ok(vec![whole(session, view, "MESSAGE_UPDATE", message).await?]),
        None => Ok(Vec::new()),
    }
}

async fn whole(
    session: &Session,
    view: &View,
    name: &'static str,
    message: Message,
) -> anyhow::Result<Told> {
    let author = message.author_id.map(UserId);
    let speaks_to_bot = message.mentions_me || author.is_some_and(|id| session.is_own(id));
    let ToldMessage {
        mut wire,
        guild,
        member,
    } = view.told(&message).await?;
    let may_read = session.terms.intents & intent::MESSAGE_CONTENT != 0;
    if guild.is_some() && !may_read && !speaks_to_bot {
        blank(&mut wire);
    }
    if guild.is_some()
        && !may_read
        && let Some(Some(parent)) = &mut wire.referenced_message
    {
        let bot = view.ids().user(view.bot()).await?;
        if parent.author.id != bot && !parent.mentions.iter().any(|one| one.id == bot) {
            blank(parent);
        }
    }
    let mut data = serde_json::to_value(&wire)?;
    if let Some(member) = member {
        data["member"] = serde_json::to_value(member.without_user())?;
    }
    Ok(Told::new(name, data).within(guild))
}

/// What Discord hides from a bot that did not ask to read messages.
fn blank(message: &mut WireMessage) {
    message.content.clear();
    message.embeds.clear();
    message.attachments.clear();
    message.components.clear();
    message.poll = None;
}

async fn together(view: &View, channel: ChannelId, all: &[MessageId]) -> anyhow::Result<Told> {
    let mut ids = Vec::with_capacity(all.len());
    for id in all {
        ids.push(view.ids().message(*id).await?);
    }
    let channel_id = view.ids().channel(channel).await?;
    let data = json!({"ids": ids, "channel_id": channel_id});
    Ok(Told::new("MESSAGE_DELETE_BULK", data))
}

async fn cleared(
    view: &View,
    (channel, message): (ChannelId, MessageId),
    emoji: Option<&str>,
) -> anyhow::Result<Vec<Told>> {
    let guild = view.guild_of(channel.0).await?;
    let (channel_id, message_id) = place(view, channel, message).await?;
    let mut data = json!({"channel_id": channel_id, "message_id": message_id});
    let name = match emoji {
        Some(emoji) => {
            data["emoji"] = json!(view.reaction_emoji(emoji).await?);
            "MESSAGE_REACTION_REMOVE_EMOJI"
        }
        None => "MESSAGE_REACTION_REMOVE_ALL",
    };
    Ok(vec![Told::new(name, data).within(guild)])
}

async fn reaction(
    view: &View,
    (channel, message): (ChannelId, MessageId),
    moved: &ReactionMoved,
) -> anyhow::Result<Vec<Told>> {
    // The count this bot is shown leaves those out, so the event must too.
    if view.store().has_blocked(view.bot(), moved.user_id).await? {
        return Ok(Vec::new());
    }
    let guild = view.guild_of(channel.0).await?;
    let (channel_id, message_id) = place(view, channel, message).await?;
    let mut data = json!({
        "user_id": view.ids().user(moved.user_id).await?,
        "channel_id": channel_id,
        "message_id": message_id,
        "emoji": view.reaction_emoji(&moved.emoji).await?,
        "burst": false,
        "type": 0,
    });
    if !moved.added {
        return Ok(vec![
            Told::new("MESSAGE_REACTION_REMOVE", data).within(guild),
        ]);
    }
    if let Some(author) = view
        .store()
        .message(message)
        .await?
        .and_then(|m| m.author_id)
    {
        data["message_author_id"] = match view.extras_of(message).await?.webhook {
            Some(webhook) => json!(view.ids().out(Kind::Webhook, webhook.id).await?),
            None => json!(view.ids().user(author).await?),
        };
    }
    if guild.is_some()
        && let Some(member) = view.member(moved.user_id).await?
    {
        data["member"] = serde_json::to_value(member)?;
    }
    Ok(vec![Told::new("MESSAGE_REACTION_ADD", data).within(guild)])
}

async fn pins(
    session: &Session,
    view: &View,
    (channel, message): (ChannelId, MessageId),
    pinned_at: Option<i64>,
) -> anyhow::Result<Vec<Told>> {
    let guild = view.guild_of(channel.0).await?;
    let data = json!({
        "channel_id": view.ids().channel(channel).await?,
        "last_pin_timestamp": pinned_at.map(iso),
    });
    let mut told = vec![Told::new("CHANNEL_PINS_UPDATE", data).within(guild)];
    told.extend(changed(session, view, channel, message).await?);
    Ok(told)
}
