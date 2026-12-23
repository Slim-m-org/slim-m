// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is chosen in a modal: menus, boxes and files.

use serde_json::Value;
use slimm_discord::component::{
    CHANNEL_SELECT, CHECKBOX, CHECKBOX_GROUP, COLOR_PICKER, Component, FILE_UPLOAD,
    MENTIONABLE_SELECT, RADIO_GROUP, ROLE_SELECT, STRING_SELECT, USER_SELECT,
};
use slimm_discord::error::FieldErrors;

use super::small;
use crate::components::form::{
    ChannelKind, FieldKind, FormField, FormOption, MAX_FILES, MAX_SMALL_TEXT_CHARS,
};
use crate::discord::compose::components::{check_options, label};

/// Of people, roles and channels.
const MAX_CHOSEN: usize = 25;

fn kind_of(component: u8) -> Option<FieldKind> {
    Some(match component {
        STRING_SELECT => FieldKind::Select,
        USER_SELECT => FieldKind::People,
        ROLE_SELECT => FieldKind::Roles,
        MENTIONABLE_SELECT => FieldKind::PeopleAndRoles,
        CHANNEL_SELECT => FieldKind::Channels,
        FILE_UPLOAD => FieldKind::Files,
        RADIO_GROUP => FieldKind::Radio,
        CHECKBOX_GROUP => FieldKind::Checkboxes,
        CHECKBOX => FieldKind::Checkbox,
        _ => return None,
    })
}

/// Makes `field` what `input` is. The numbers are held to what there is, as in a message's menus.
pub(super) fn fill(input: &Component, at: &str, field: &mut FormField, wrong: &mut FieldErrors) {
    let Some(kind) = kind_of(input.kind) else {
        let said = match input.kind {
            COLOR_PICKER => "This server has no colour picker in a form.",
            _ => "Value of field \"type\" must be one of (3, 4, 5, 6, 7, 8, 19, 21, 22, 23).",
        };
        wrong.add(&format!("{at}.type"), "UNION_TYPE_CHOICES", said);
        return;
    };
    field.kind = kind;
    if input.disabled {
        let said = "A component in a modal cannot be disabled.";
        wrong.add(&format!("{at}.disabled"), "BASE_TYPE_CHOICES", said);
    }
    let most = match kind {
        FieldKind::Select => options(input, (1, 25), at, field, wrong),
        FieldKind::Radio => options(input, (2, 10), at, field, wrong),
        FieldKind::Checkboxes => options(input, (1, 10), at, field, wrong),
        FieldKind::Checkbox => {
            field.checked = input.extra.get("default") == Some(&Value::Bool(true));
            return;
        }
        FieldKind::Files => {
            field.file_types = strings(input.extra.get("file_types"));
            usize::from(MAX_FILES)
        }
        _ => MAX_CHOSEN,
    };
    let most = u8::try_from(most).unwrap_or(u8::MAX).max(1);
    let number = |given: Option<i64>| given.and_then(|given| u8::try_from(given).ok());
    let is_group = kind == FieldKind::Checkboxes;
    let usual = if is_group { most } else { 1 };
    let max_values = match kind {
        FieldKind::Radio => 1,
        _ => number(input.max_values).unwrap_or(usual).clamp(1, most),
    };
    let usual = u8::from(!is_group || field.required);
    let min_values = number(input.min_values).unwrap_or(usual).min(max_values);
    (field.min_values, field.max_values) = (Some(min_values), Some(max_values));
    chosen_at_first(input, usize::from(max_values), field);
    if kind == FieldKind::Channels {
        channel_kinds(input, at, field, wrong);
    }
}

fn options(
    input: &Component,
    (least, most): (usize, usize),
    at: &str,
    field: &mut FormField,
    wrong: &mut FieldErrors,
) -> usize {
    let sent = input.options.as_deref().unwrap_or_default();
    if !(least..=most).contains(&sent.len()) {
        let said = format!("Must be between {least} and {most} in length.");
        wrong.add(&format!("{at}.options"), "BASE_TYPE_BAD_LENGTH", said);
    }
    check_options(sent, at, wrong);
    let mut seen = std::collections::HashSet::new();
    for (number, option) in sent.iter().enumerate() {
        if !seen.insert(option.value.as_str()) {
            let said = "The specified option value is already used";
            let at = format!("{at}.options.{number}.value");
            wrong.add(&at, "COMPONENT_OPTION_VALUE_DUPLICATED", said);
        }
    }
    let native = sent.iter().map(|option| FormOption {
        label: label(
            Some(&option.label),
            option.emoji.as_ref(),
            MAX_SMALL_TEXT_CHARS,
        ),
        value: option.value.clone(),
        description: small(option.description.as_deref()),
        default: option.default,
    });
    field.options = native.collect();
    sent.len()
}

/// Cut to what may be chosen, since a bot that offers too much still means its form.
fn chosen_at_first(input: &Component, most: usize, field: &mut FormField) {
    let chosen = field.options.iter_mut().filter(|option| option.default);
    for option in chosen.skip(most) {
        option.default = false;
    }
    let ids = input.extra.get("default_values").and_then(Value::as_array);
    let ids = ids
        .into_iter()
        .flatten()
        .filter_map(|one| one["id"].as_str());
    field.default_values = ids.take(most).map(str::to_owned).collect();
}

/// Kinds this server has nothing like are left out, but a menu of nothing else is refused.
fn channel_kinds(input: &Component, at: &str, field: &mut FormField, wrong: &mut FieldErrors) {
    let asked = input.extra.get("channel_types").and_then(Value::as_array);
    let Some(asked) = asked.filter(|asked| !asked.is_empty()) else {
        return;
    };
    for kind in asked.iter().filter_map(Value::as_u64) {
        let kinds: &[ChannelKind] = match kind {
            0 => &[ChannelKind::Text, ChannelKind::Canvas],
            // A forum is a text channel for the people here.
            15 => &[ChannelKind::Text],
            2 => &[ChannelKind::Voice],
            4 => &[ChannelKind::Category],
            11 => &[ChannelKind::Thread],
            12 => &[ChannelKind::PrivateThread],
            _ => &[],
        };
        for kind in kinds {
            if !field.channel_kinds.contains(kind) {
                field.channel_kinds.push(*kind);
            }
        }
    }
    if field.channel_kinds.is_empty() {
        let said = "This server has no channels of these types.";
        wrong.add(&format!("{at}.channel_types"), "BASE_TYPE_CHOICES", said);
    }
}

fn strings(list: Option<&Value>) -> Vec<String> {
    let list = list.and_then(Value::as_array).into_iter().flatten();
    list.filter_map(Value::as_str).map(str::to_owned).collect()
}
