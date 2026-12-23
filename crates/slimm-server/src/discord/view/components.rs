// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stored buttons and menus as Discord's components.

use slimm_discord::attachment::Attachment;
use slimm_discord::component::{
    BUTTON, Component, Media, STRING_SELECT, STYLE_DANGER, STYLE_LINK, STYLE_PRIMARY,
    STYLE_SECONDARY, STYLE_SUCCESS, SelectOption, answered, numbered,
};

use crate::components::select::Select;
use crate::components::{Button, ButtonStyle};
use crate::discord::cdn::file_id;
use crate::discord::extras::{ControlExtra, Extras};
use crate::discord::native::dto::Message;

/// The stored rows with styles, emoji and menu kinds put back in, or the layout as it was sent.
pub(super) fn components(
    message: &Message,
    extras: &Extras,
    files: &[Attachment],
) -> Vec<Component> {
    if !extras.layout.is_empty() && extras.text_of(&message.content).is_some() {
        let media = |address: &str| media(message, files, address);
        return answered(extras.layout.clone(), &media);
    }
    let rows = message.components.clone();
    let rows = rows.into_iter().map(|row| {
        let menu = row.select.map(|select| menu(select, extras));
        let buttons = row.buttons.into_iter().map(|one| button(one, extras));
        Component::row(buttons.chain(menu).collect())
    });
    numbered(rows.collect())
}

/// What an address in a layout stands for: one of the message's own files, or something elsewhere.
fn media(message: &Message, files: &[Attachment], address: &str) -> Media {
    let name = address.strip_prefix("attachment://");
    let file = name.and_then(|name| files.iter().find(|file| file.filename == name));
    match file {
        Some(file) => Media {
            id: file.id,
            url: file.url.clone(),
            attached: Some((file.filename.clone(), file.size)),
        },
        None => Media {
            id: file_id(message.id, address),
            url: address.to_owned(),
            attached: None,
        },
    }
}

fn button(button: Button, extras: &Extras) -> Component {
    let name = button.custom_id.as_ref().or(button.url.as_ref());
    let extra = name.and_then(|name| extras.controls.get(name)).cloned();
    let ControlExtra {
        style,
        emoji,
        no_label,
        label,
        url,
        disabled,
        ..
    } = extra.unwrap_or_default();
    let native = match button.style {
        ButtonStyle::Primary => STYLE_PRIMARY,
        ButtonStyle::Secondary => STYLE_SECONDARY,
        ButtonStyle::Success => STYLE_SUCCESS,
        ButtonStyle::Danger => STYLE_DANGER,
        ButtonStyle::Link => STYLE_LINK,
    };
    Component {
        kind: BUTTON,
        style: Some(style.unwrap_or(native)),
        label: (!no_label).then(|| label.unwrap_or(button.label)),
        emoji,
        custom_id: button.custom_id.filter(|_| url.is_none()),
        url: url.or(button.url),
        disabled: disabled.unwrap_or(button.disabled),
        ..Component::default()
    }
}

fn menu(select: Select, extras: &Extras) -> Component {
    let extra = extras
        .controls
        .get(&select.custom_id)
        .cloned()
        .unwrap_or_default();
    let kind = extra.kind.unwrap_or(STRING_SELECT);
    let options = select.options.into_iter().map(|option| SelectOption {
        emoji: extra.option_emoji.get(&option.value).cloned(),
        label: match extra.option_labels.get(&option.value) {
            Some(sent) => sent.clone(),
            None => option.label,
        },
        value: option.value,
        description: option.description,
        default: false,
    });
    let mut rest = serde_json::Map::new();
    if let Some(types) = &extra.channel_types {
        rest.insert("channel_types".to_owned(), types.clone());
    }
    Component {
        kind,
        extra: rest,
        custom_id: Some(select.custom_id),
        placeholder: select.placeholder,
        options: (kind == STRING_SELECT).then(|| options.collect()),
        min_values: Some(select.min_values.into()),
        max_values: Some(select.max_values.into()),
        disabled: select.disabled,
        ..Component::default()
    }
}
