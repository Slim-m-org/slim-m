// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's modal as a native form.

use slimm_discord::component::{ACTION_ROW, Component, LABEL, TEXT_DISPLAY, TEXT_INPUT};
use slimm_discord::error::FieldErrors;
use slimm_discord::interaction::Modal;
use slimm_discord::text::with_standard_emoji;

use crate::components::form::{
    Form, FormField, MAX_FIELD_CHARS, MAX_FIELDS, MAX_LABEL_CHARS, MAX_PLACEHOLDER_CHARS,
};
use crate::hidden_chars::{draws_nothing, plain_label};

const TITLE_MAX: usize = 45;
const LONG_TEXT: u8 = 2;

fn cut(text: &str, most: usize) -> String {
    text.chars().take(most).collect()
}

fn cut_line(text: &str, most: usize) -> String {
    cut(&plain_label(&with_standard_emoji(text)), most)
}

pub(crate) fn form(modal: &Modal) -> Result<Form, FieldErrors> {
    let mut wrong = FieldErrors::default();
    wrong.length("custom_id", &modal.custom_id, 1, 100);
    wrong.length("title", &modal.title, 1, TITLE_MAX);
    let mut fields = Vec::new();
    for (at, one) in modal.components.iter().enumerate() {
        let inside = match one.kind {
            ACTION_ROW => one.components.first(),
            LABEL => one.component.as_deref(),
            TEXT_DISPLAY => continue,
            _ => None,
        };
        match inside {
            Some(input) if input.kind == TEXT_INPUT => {
                fields.push(field(one, input, at, &mut wrong));
            }
            _ => {
                let said = "This server only shows text inputs in a modal.";
                wrong.add(&format!("components.{at}"), "COMPONENT_TYPE_INVALID", said);
            }
        }
    }
    if fields.is_empty() || fields.len() > MAX_FIELDS {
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

/// `around` is the row or label that holds the input; a label brings the text.
fn field(around: &Component, input: &Component, at: usize, wrong: &mut FieldErrors) -> FormField {
    let label = around.label.as_ref().or(input.label.as_ref());
    if label.is_none_or(|label| label.trim().is_empty()) {
        wrong.required(&format!("components.{at}.label"));
    }
    let custom_id = input.custom_id.clone().unwrap_or_default();
    wrong.length(&format!("components.{at}.custom_id"), &custom_id, 1, 100);
    let described = around
        .extra
        .get("description")
        .and_then(|text| text.as_str());
    let hint = input.placeholder.as_deref().or(described);
    let most = input.max_length.and_then(|most| usize::try_from(most).ok());
    let max_length = most.unwrap_or(MAX_FIELD_CHARS).clamp(1, MAX_FIELD_CHARS);
    let filled = |text: &&str| !draws_nothing(text);
    FormField {
        custom_id,
        label: cut_line(label.map_or("", String::as_str), MAX_LABEL_CHARS),
        placeholder: hint
            .filter(filled)
            .map(|hint| cut_line(hint, MAX_PLACEHOLDER_CHARS)),
        value: input
            .value
            .as_deref()
            .filter(filled)
            .map(|text| cut(text, max_length)),
        required: input.required.unwrap_or(true),
        multiline: input.style == Some(LONG_TEXT),
        max_length,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn made(components: serde_json::Value) -> Result<Form, FieldErrors> {
        let modal = json!({"custom_id": "m", "title": "Feedback", "components": components});
        form(&serde_json::from_value(modal).unwrap())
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
        let [name, why] = form.fields.as_slice() else {
            panic!("two fields");
        };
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
        let menu = json!([{"type": 18, "label": "L", "component": {"type": 3, "custom_id": "x"}}]);
        assert!(made(menu).is_err());
    }
}
