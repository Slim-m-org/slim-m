// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The object a bot is sent when somebody uses its command, control or form.

use std::collections::HashMap;

use serde_json::{Map, Value, json};
use slimm_discord::component::{
    BUTTON, CHANNEL_SELECT, CHECKBOX, CHECKBOX_GROUP, Component, MENTIONABLE_SELECT, RADIO_GROUP,
    STRING_SELECT, TEXT_INPUT, USER_SELECT,
};
use slimm_discord::ids::Kind;
use slimm_discord::interaction::{Interaction as Wire, InteractionData, Modal, Resolved};
use uuid::Uuid;

use super::resolved::Finder;
use super::{Pass, number, wire_kind};
use crate::discord::view::View;
use crate::ids::{ChannelId, RoleId, UserId};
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
    Map::from_iter([("0".to_owned(), Value::from(guild))])
}

async fn data(
    view: &View,
    interaction: &Interaction,
    input: &InteractionInput,
    channel: &Channel,
) -> anyhow::Result<InteractionData> {
    if let Some(run) = &input.command {
        return command(view, run, channel.id).await;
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
            let modal = modal.unwrap_or_default().components;
            let mut finder = Finder::new(view, channel.id);
            let picked = pick(view, &modal, input, &mut finder).await?;
            data.components = answered(modal, input, &picked);
            data.resolved = finder.done();
        }
        InteractionKind::Select => {
            let kind = menu_kind(view, interaction).await?;
            let mut finder = Finder::new(view, channel.id);
            let values = match kind {
                STRING_SELECT => input.values.clone(),
                _ => numbers(view, kind, &input.values).await?,
            };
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

/// By field, the numbers of the people, roles and channels chosen in a form.
type Picked = HashMap<String, Vec<String>>;

async fn pick(
    view: &View,
    modal: &[Component],
    input: &InteractionInput,
    finder: &mut Finder<'_>,
) -> anyhow::Result<Picked> {
    let mut asked = Vec::new();
    for component in modal {
        component.walk(&mut |one| asked.push(one));
    }
    let mut picked = Picked::new();
    for one in asked
        .into_iter()
        .filter(|one| one.is_select() && one.kind != STRING_SELECT)
    {
        let name = one.custom_id.clone().unwrap_or_default();
        let chosen = input.choices.get(&name).map_or(&[][..], Vec::as_slice);
        let numbers = numbers(view, one.kind, chosen).await?;
        finder.menu(one.kind, &numbers).await?;
        picked.insert(name, numbers);
    }
    Ok(picked)
}

/// The numbers of the people, roles or channels picked in a menu of `kind`.
async fn numbers(view: &View, kind: u8, picked: &[String]) -> anyhow::Result<Vec<String>> {
    let ids = view.ids();
    let mut numbers = Vec::with_capacity(picked.len());
    for id in picked.iter().filter_map(|id| Uuid::parse_str(id).ok()) {
        let is_person = view.person(UserId(id)).await?.is_some();
        let number = match kind {
            USER_SELECT => ids.user(UserId(id)).await?,
            MENTIONABLE_SELECT if is_person => ids.user(UserId(id)).await?,
            CHANNEL_SELECT => ids.channel(ChannelId(id)).await?,
            _ => ids.role(RoleId(id)).await?,
        };
        numbers.push(number.to_string());
    }
    Ok(numbers)
}

/// The form's layout with nothing left but each field and what was entered into it.
fn answered(
    components: Vec<Component>,
    input: &InteractionInput,
    picked: &Picked,
) -> Vec<Component> {
    let answer = |one: Component| -> Component {
        let id = one.custom_id.clone().unwrap_or_default();
        let typed = input.fields.get(&id).cloned().unwrap_or_default();
        let chosen = picked.get(&id).or_else(|| input.choices.get(&id));
        let chosen = chosen.cloned().unwrap_or_default();
        let mut shown = Component {
            kind: one.kind,
            id: one.id,
            ..Component::default()
        };
        // A radio group's empty answer is null, and a checkbox answers with a boolean.
        let mut put = |name: &str, value: Value| {
            shown.custom_id = one.custom_id.clone();
            shown.extra.insert(name.to_owned(), value);
        };
        match one.kind {
            TEXT_INPUT => put("value", Value::from(typed)),
            CHECKBOX => put("value", Value::from(typed == "true")),
            RADIO_GROUP => put("value", Value::from(chosen.first().cloned())),
            CHECKBOX_GROUP => put("values", Value::from(chosen)),
            _ if one.is_select() => put("values", Value::from(chosen)),
            _ => {
                shown.components = answered(one.components, input, picked);
                shown.component = one.component.map(|child| {
                    let mut child = answered(vec![*child], input, picked);
                    Box::new(child.pop().unwrap_or_default())
                });
            }
        }
        shown
    };
    components.into_iter().map(answer).collect()
}

async fn command(
    view: &View,
    run: &CommandRun,
    channel: ChannelId,
) -> anyhow::Result<InteractionData> {
    let mut finder = Finder::new(view, channel);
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_form_is_answered_in_the_layout_it_was_sent_in() {
        let sent = json!([
            {"type": 1, "components": [{"type": 4, "custom_id": "a", "label": "A", "style": 1}]},
            {"type": 18, "label": "B", "component": {"type": 4, "custom_id": "b", "style": 2}},
            {"type": 18, "label": "C", "component": {"type": 3, "custom_id": "c"}},
            {"type": 18, "label": "D", "component": {"type": 23, "custom_id": "d"}},
            {"type": 18, "label": "E", "component": {"type": 21, "custom_id": "e"}},
        ]);
        let input = InteractionInput {
            fields: [
                ("a".to_owned(), "x".to_owned()),
                ("b".to_owned(), "y".to_owned()),
                ("d".to_owned(), "true".to_owned()),
            ]
            .into(),
            choices: [("c".to_owned(), vec!["one".to_owned()])].into(),
            ..InteractionInput::default()
        };
        let back = answered(
            serde_json::from_value(sent).unwrap(),
            &input,
            &Picked::new(),
        );
        let expected = json!([
            {"type": 1, "components": [{"type": 4, "custom_id": "a", "value": "x"}]},
            {"type": 18, "component": {"type": 4, "custom_id": "b", "value": "y"}},
            {"type": 18, "component": {"type": 3, "custom_id": "c", "values": ["one"]}},
            {"type": 18, "component": {"type": 23, "custom_id": "d", "value": true}},
            {"type": 18, "component": {"type": 21, "custom_id": "e", "value": null}},
        ]);
        assert_eq!(serde_json::to_value(back).unwrap(), expected);
    }
}
