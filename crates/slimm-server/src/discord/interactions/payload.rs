// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The object a bot is sent when somebody uses its command, control or form.

use serde_json::{Map, Value, json};
use slimm_discord::component::{BUTTON, STRING_SELECT, numbered};
use slimm_discord::ids::Kind;
use slimm_discord::interaction::{Interaction as Wire, InteractionData, Modal, Resolved};

use super::resolved::Finder;
use super::submitted::answered;
use super::{Pass, number, wire_kind};
use crate::discord::view::View;
use crate::ids::{ChannelId, UserId};
use crate::store::{Channel, CommandRun, Interaction, InteractionInput, InteractionKind};

const IN_GUILD: u8 = 0;
const IN_BOT_DM: u8 = 1;
const ATTACHMENT_LIMIT: u64 = 10 * 1024 * 1024;

/// `None` when there is nothing to send: a native control, or a person or channel since gone.
pub(crate) async fn payload(
    view: &View,
    interaction: &Interaction,
    input: &InteractionInput,
) -> anyhow::Result<Option<Wire>> {
    let Some(kind) = wire_kind(interaction.kind) else {
        return Ok(None);
    };
    let Some(channel) = view.store().channel(interaction.channel_id).await? else {
        return Ok(None);
    };
    let place = view.channel(&channel).await?;
    let person = interaction.clicker_id;
    let Some(user) = view.user(person).await? else {
        return Ok(None);
    };
    let bot = view.ids().user(view.bot()).await?;
    let store = view.store();
    let theirs = store.permissions_in_channel(person, channel.id).await?;
    let ours = store.permissions_in_channel(view.bot(), channel.id).await?;
    let theirs = view.rights_shown(person, theirs, Some(channel.id)).await?;
    let theirs = theirs.to_string();
    let ours = view
        .rights_shown(view.bot(), ours, Some(channel.id))
        .await?;

    let mut shown = serde_json::to_value(&place)?;
    shown["permissions"] = Value::from(theirs.clone());
    let mut wire = Wire {
        id: number(interaction.wire_id),
        application_id: bot,
        kind,
        token: Pass::of(interaction).token(&store.discord_key().await?),
        version: 1,
        guild_id: place.guild_id,
        channel_id: Some(place.id),
        channel: Some(shown),
        app_permissions: ours.to_string(),
        locale: "en-US".to_owned(),
        context: IN_BOT_DM,
        attachment_size_limit: ATTACHMENT_LIMIT,
        data: Some(data(view, interaction, input, &channel).await?),
        ..Wire::default()
    };
    match place.guild_id {
        Some(guild) => {
            wire.context = IN_GUILD;
            wire.guild_locale = Some("en-US".to_owned());
            wire.guild = Some(json!({"id": guild, "locale": "en-US", "features": []}));
            wire.authorizing_integration_owners = owners(guild.to_string());
            let mut member = view.member(person).await?.unwrap_or_default();
            member.permissions = Some(theirs);
            member.user.get_or_insert(user);
            wire.member = Some(member);
        }
        None => {
            wire.authorizing_integration_owners = owners("0".to_owned());
            wire.user = Some(user);
        }
    }
    if let Some(source) = interaction.message_id
        && matches!(
            interaction.kind,
            InteractionKind::Button | InteractionKind::Select | InteractionKind::FormSubmit
        )
    {
        wire.message = view.any_message(channel.id, source).await?.map(Box::new);
    }
    Ok(Some(wire))
}

fn owners(guild: String) -> Map<String, Value> {
    crate::arrange::object_of([("0".to_owned(), Value::from(guild))])
}

async fn data(
    view: &View,
    interaction: &Interaction,
    input: &InteractionInput,
    channel: &Channel,
) -> anyhow::Result<InteractionData> {
    if let Some(run) = &input.command {
        return command(view, run, (channel.id, interaction.clicker_id)).await;
    }
    let mut data = InteractionData {
        custom_id: Some(interaction.custom_id.clone()),
        ..InteractionData::default()
    };
    match interaction.kind {
        InteractionKind::FormSubmit => {
            let modal = match input.origin_id {
                Some(origin) => view.store().discord_modal(origin).await?,
                None => None,
            };
            let modal = modal.and_then(|sent| serde_json::from_str::<Modal>(&sent).ok());
            let sent = numbered(modal.unwrap_or_default().components);
            let mut finder = Finder::new(view, channel.id, interaction.clicker_id);
            let chosen = finder.form(&sent, interaction, input).await?;
            data.components = answered(sent, &input.answers.fields, &chosen);
            data.resolved = finder.done();
        }
        InteractionKind::Select => {
            let kind = menu_kind(view, interaction).await?;
            let mut finder = Finder::new(view, channel.id, interaction.clicker_id);
            let mut values = Vec::with_capacity(input.values.len());
            for value in &input.values {
                values.extend(finder.number(kind, value).await?);
            }
            finder.menu(kind, &values).await?;
            data.component_type = Some(kind);
            data.values = Some(values);
            data.resolved = finder.done();
        }
        _ => data.component_type = Some(BUTTON),
    }
    Ok(data)
}

/// Which of Discord's menus the pressed one was sent as.
async fn menu_kind(view: &View, interaction: &Interaction) -> anyhow::Result<u8> {
    let Some(message) = interaction.message_id else {
        return Ok(STRING_SELECT);
    };
    let extras = view.extras_of(message).await?;
    let control = extras.controls.get(&interaction.custom_id);
    Ok(control
        .and_then(|control| control.kind)
        .unwrap_or(STRING_SELECT))
}

async fn command(
    view: &View,
    run: &CommandRun,
    (channel, person): (ChannelId, UserId),
) -> anyhow::Result<InteractionData> {
    let mut finder = Finder::new(view, channel, person);
    let mut options = run.options.clone();
    super::texts::to_discord_texts(view, &mut options).await?;
    finder.options(&options).await?;
    let mut target = None;
    if let Some(user) = run.target_user {
        target = Some(finder.user(user).await?);
    }
    if let Some(message) = run.target_message {
        target = finder.message(message).await?;
    }
    Ok(InteractionData {
        id: Some(view.ids().out(Kind::Command, run.id).await?),
        name: Some(run.name.clone()),
        kind: Some(run.kind),
        options,
        guild_id: match run.in_guild {
            true => Some(view.guild_id().await?),
            false => None,
        },
        target_id: target,
        resolved: finder.done(),
        ..InteractionData::default()
    })
}

/// Left out when empty, as Discord does.
pub(super) fn unless_empty(resolved: Resolved) -> Option<Resolved> {
    (!resolved.is_empty()).then_some(resolved)
}
