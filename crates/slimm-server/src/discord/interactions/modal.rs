// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's modal as a native form.

use std::collections::HashMap;

use serde_json::Value;
use slimm_discord::component::{
    ACTION_ROW, CHANNEL_SELECT, CHECKBOX, CHECKBOX_GROUP, Component, LABEL, MENTIONABLE_SELECT,
    RADIO_GROUP, ROLE_SELECT, STRING_SELECT, TEXT_DISPLAY, TEXT_INPUT, USER_SELECT,
};
use slimm_discord::error::FieldErrors;
use slimm_discord::ids::Snowflake;
use slimm_discord::interaction::Modal;
use slimm_discord::text::{NativeNames, to_native, with_standard_emoji};

use crate::components::SelectOption;
use crate::components::form::{
    FieldKind, Form, FormField, MAX_DESCRIPTION_CHARS, MAX_FIELD_CHARS, MAX_FIELDS,
    MAX_LABEL_CHARS, MAX_NOTE_CHARS, MAX_PICKED, MAX_PLACEHOLDER_CHARS,
};
use crate::discord::compose::{label, small_text};
use crate::hidden_chars::{draws_nothing, plain_label};

const TITLE_MAX: usize = 45;
const LONG_TEXT: u8 = 2;
const OPTIONS_MAX: usize = 25;

fn cut(text: &str, most: usize) -> String {
    text.chars().take(most).collect()
}

fn cut_line(text: &str, most: usize) -> String {
    cut(&plain_label(&with_standard_emoji(text)), most)
}

/// What the text of a form is shown as, and the ids behind its preset choices.
#[derive(Default)]
pub(crate) struct Known {
    pub(crate) names: NativeNames,
    pub(crate) picked: HashMap<Snowflake, String>,
}

/// Every text that may name somebody.
pub(crate) fn texts(modal: &Modal) -> Vec<&str> {
    let texts = modal.components.iter().filter_map(|one| match one.kind {
        TEXT_DISPLAY => one.content.as_deref(),
        _ => None,
    });
    texts.collect()
}

/// The people, roles and channels chosen before anybody opens the form, with their kind.
pub(crate) fn presets(modal: &Modal) -> Vec<(String, Snowflake)> {
    let inside = modal.components.iter().filter_map(|one| inside(one));
    inside.flat_map(preset).collect()
}

fn preset(input: &Component) -> Vec<(String, Snowflake)> {
    let values = input.extra.get("default_values").and_then(Value::as_array);
    let read = |value: &Value| {
        let id = Snowflake::parse(value["id"].as_str()?)?;
        Some((value["type"].as_str()?.to_owned(), id))
    };
    values.into_iter().flatten().filter_map(read).collect()
}

fn inside(one: &Component) -> Option<&Component> {
    match one.kind {
        ACTION_ROW => one.components.first(),
        LABEL => one.component.as_deref(),
        _ => None,
    }
}

pub(crate) fn form(modal: &Modal, known: &Known) -> Result<Form, FieldErrors> {
    let mut wrong = FieldErrors::default();
    wrong.length("custom_id", &modal.custom_id, 1, 100);
    wrong.length("title", &modal.title, 1, TITLE_MAX);
    let mut fields = Vec::new();
    for (at, one) in modal.components.iter().enumerate() {
        if one.kind == TEXT_DISPLAY {
            fields.extend(note(one, at, known));
            continue;
        }
        match inside(one).and_then(|input| Some((input, kind_of(one, input)?))) {
            Some((input, kind)) => {
                fields.push(field((one, input), (kind, at), known, &mut wrong));
            }
            None => {
                let said = "This server cannot show this in a modal.";
                wrong.add(&format!("components.{at}"), "COMPONENT_TYPE_INVALID", said);
            }
        }
    }
    let asked = fields.iter().filter(|f| f.kind != FieldKind::Note).count();
    if !(1..=MAX_FIELDS).contains(&asked) {
        let said = "Must be between 1 and 5 in length.";
        wrong.add("components", "BASE_TYPE_BAD_LENGTH", said);
    }
    wrong.done()?;
    Ok(Form {
        custom_id: modal.custom_id.clone(),
        title: cut_line(&modal.title, TITLE_MAX),
        submit_label: None,
        fields,
    })
}

/// `None` for a control that has no place in a form here, such as a file upload.
fn kind_of(around: &Component, input: &Component) -> Option<FieldKind> {
    if around.kind == ACTION_ROW && input.kind != TEXT_INPUT {
        return None;
    }
    Some(match input.kind {
        TEXT_INPUT => FieldKind::Text,
        STRING_SELECT => FieldKind::Select,
        USER_SELECT => FieldKind::Person,
        ROLE_SELECT => FieldKind::Role,
        MENTIONABLE_SELECT => FieldKind::PersonOrRole,
        CHANNEL_SELECT => FieldKind::Channel,
        RADIO_GROUP => FieldKind::Radio,
        CHECKBOX_GROUP => FieldKind::Checkboxes,
        CHECKBOX => FieldKind::Checkbox,
        _ => return None,
    })
}

/// Plain text between the fields, which nobody answers.
fn note(one: &Component, at: usize, known: &Known) -> Option<FormField> {
    let text = to_native(one.content.as_deref()?, &known.names, None);
    let text = with_standard_emoji(&text);
    (!draws_nothing(&text)).then(|| FormField {
        custom_id: format!("note {at}"),
        kind: FieldKind::Note,
        description: Some(cut(&text, MAX_NOTE_CHARS)),
        ..FormField::default()
    })
}

/// `around` is the row or label that holds the input; a label brings the text.
fn field(
    (around, input): (&Component, &Component),
    (kind, at): (FieldKind, usize),
    known: &Known,
    wrong: &mut FieldErrors,
) -> FormField {
    let label = around.label.as_ref().or(input.label.as_ref());
    if label.is_none_or(|label| label.trim().is_empty()) {
        wrong.required(&format!("components.{at}.label"));
    }
    let custom_id = input.custom_id.clone().unwrap_or_default();
    let place = match around.kind {
        LABEL => format!("components.{at}.component"),
        _ => format!("components.{at}.components.0"),
    };
    wrong.length(&format!("{place}.custom_id"), &custom_id, 1, 100);
    let filled = |text: &&str| !draws_nothing(text);
    let described = around.extra.get("description").and_then(Value::as_str);
    let described = described.filter(filled);
    let base = FormField {
        custom_id,
        kind,
        label: cut_line(label.map_or("", String::as_str), MAX_LABEL_CHARS),
        required: input.required.unwrap_or(kind != FieldKind::Checkbox),
        max_length: MAX_FIELD_CHARS,
        ..FormField::default()
    };
    if kind == FieldKind::Text {
        return typed(input, described, base);
    }
    let options: Vec<SelectOption> = input.options.iter().flatten().map(option).collect();
    if kind.has_options() && !(1..=OPTIONS_MAX).contains(&options.len()) {
        let said = "Must be between 1 and 25 in length.";
        wrong.add(&format!("{place}.options"), "BASE_TYPE_BAD_LENGTH", said);
    }
    let most = match kind {
        FieldKind::Radio | FieldKind::Checkbox => 1,
        _ if kind.has_options() => u8::try_from(options.len()).unwrap_or(1).max(1),
        _ => MAX_PICKED,
    };
    let bound = |value: Option<i64>, otherwise: u8| {
        let value = value.and_then(|value| u8::try_from(value).ok());
        value.unwrap_or(otherwise).min(most)
    };
    // Discord takes any number of ticks where nothing is said, and one choice from a menu.
    let usual = if kind == FieldKind::Checkboxes {
        most
    } else {
        1
    };
    let max = bound(input.max_values, usual).max(1);
    let min = bound(input.min_values, u8::from(base.required)).min(max);
    let ticked = input.options.iter().flatten().filter(|one| one.default);
    let mut chosen: Vec<String> = match kind.is_picked() {
        true => preset(input)
            .iter()
            .filter_map(|(_, id)| known.picked.get(id).cloned())
            .collect(),
        false => ticked.map(|one| one.value.clone()).collect(),
    };
    chosen.truncate(usize::from(max));
    let takes_choices = kind != FieldKind::Checkbox;
    FormField {
        description: described.map(|text| cut_line(text, MAX_DESCRIPTION_CHARS)),
        placeholder: hint(input.placeholder.as_deref()),
        options,
        min_values: takes_choices.then_some(min),
        max_values: takes_choices.then_some(max),
        chosen,
        channel_kinds: channel_kinds(input),
        value: starts_ticked(input, kind).then(|| true.to_string()),
        ..base
    }
}

fn starts_ticked(input: &Component, kind: FieldKind) -> bool {
    kind == FieldKind::Checkbox && input.extra.get("default") == Some(&Value::Bool(true))
}

fn hint(text: Option<&str>) -> Option<String> {
    let text = text.filter(|text| !draws_nothing(text))?;
    Some(cut_line(text, MAX_PLACEHOLDER_CHARS))
}

/// A text field, whose description older apps only show as its placeholder.
fn typed(input: &Component, described: Option<&str>, base: FormField) -> FormField {
    let most = input.max_length.and_then(|most| usize::try_from(most).ok());
    let max_length = most.unwrap_or(MAX_FIELD_CHARS).clamp(1, MAX_FIELD_CHARS);
    let own = hint(input.placeholder.as_deref());
    let below = own.is_some().then_some(described).flatten();
    let value = input.value.as_deref().filter(|text| !draws_nothing(text));
    FormField {
        description: below.map(|text| cut_line(text, MAX_DESCRIPTION_CHARS)),
        placeholder: own.or_else(|| hint(described)),
        value: value.map(|text| cut(text, max_length)),
        multiline: input.style == Some(LONG_TEXT),
        max_length,
        ..base
    }
}

fn option(sent: &slimm_discord::component::SelectOption) -> SelectOption {
    SelectOption {
        label: label(Some(&sent.label), sent.emoji.as_ref()),
        value: sent.value.clone(),
        description: small_text(sent.description.as_ref()),
    }
}

/// Only what slim-m tells apart; a category or a thread cannot be picked.
fn channel_kinds(input: &Component) -> Vec<String> {
    let types = input.extra.get("channel_types").and_then(Value::as_array);
    let types: Vec<u64> = types
        .into_iter()
        .flatten()
        .filter_map(Value::as_u64)
        .collect();
    let mut kinds = Vec::new();
    for (kind, theirs) in [("text", [0, 5, 15]), ("voice", [2, 13, 13])] {
        if types.iter().any(|one| theirs.contains(one)) {
            kinds.push(kind.to_owned());
        }
    }
    kinds
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn made(components: serde_json::Value) -> Result<Form, FieldErrors> {
        let modal = json!({"custom_id": "m", "title": "Feedback", "components": components});
        form(&serde_json::from_value(modal).unwrap(), &Known::default())
    }

    #[test]
    fn both_layouts_become_fields() {
        let form = made(json!([
            {"type": 10, "content": "Hello"},
            {"type": 1, "components": [
                {"type": 4, "custom_id": "a", "label": "Name", "style": 1, "max_length": 4000}]},
            {"type": 18, "label": "Why", "description": "In a few words", "component":
                {"type": 4, "custom_id": "b", "style": 2, "required": false}},
        ]))
        .unwrap();
        let [hello, name, why] = form.fields.as_slice() else {
            panic!("a note and two fields");
        };
        assert_eq!(hello.description.as_deref(), Some("Hello"));
        assert_eq!(
            (name.label.as_str(), name.max_length),
            ("Name", MAX_FIELD_CHARS)
        );
        assert!(why.multiline && !why.required);
        assert_eq!(why.placeholder.as_deref(), Some("In a few words"));
    }

    #[test]
    fn what_a_form_cannot_show_is_refused() {
        assert!(made(json!([])).is_err());
        let empty = json!([{"type": 18, "label": "L", "component": {"type": 3, "custom_id": "x"}}]);
        assert!(made(empty).is_err());
        let upload =
            json!([{"type": 18, "label": "L", "component": {"type": 19, "custom_id": "x"}}]);
        assert!(made(upload).is_err());
    }

    #[test]
    fn every_kind_of_choice_becomes_a_field_with_its_bounds() {
        let options =
            json!([{"label": "A", "value": "a"}, {"label": "B", "value": "b", "default": true}]);
        let inside = |component: serde_json::Value| json!({"type": 18, "label": "L", "description": "D", "component": component});
        let form = made(json!([
            inside(json!({"type": 3, "custom_id": "menu", "options": options, "max_values": 9})),
            inside(
                json!({"type": 21, "custom_id": "radio", "options": options, "required": false})
            ),
            inside(json!({"type": 22, "custom_id": "ticks", "options": options})),
            inside(json!({"type": 23, "custom_id": "tick"})),
            inside(json!({"type": 8, "custom_id": "place", "channel_types": [2]})),
        ]))
        .unwrap();
        let seen: Vec<_> = form
            .fields
            .iter()
            .map(|f| (f.kind, f.min_values, f.max_values, f.required))
            .collect();
        assert_eq!(
            seen,
            [
                (FieldKind::Select, Some(1), Some(2), true),
                (FieldKind::Radio, Some(0), Some(1), false),
                (FieldKind::Checkboxes, Some(1), Some(2), true),
                (FieldKind::Checkbox, None, None, false),
                (FieldKind::Channel, Some(1), Some(1), true),
            ]
        );
        assert_eq!(form.fields[0].chosen, ["b"]);
        assert_eq!(form.fields[0].description.as_deref(), Some("D"));
        assert_eq!(form.fields[4].channel_kinds, ["voice"]);
        let mut form = form;
        let hidden = crate::http::hidden_chars::is_hidden_char;
        assert_eq!(crate::components::form::validate(&mut form, hidden), Ok(()));
    }
}
