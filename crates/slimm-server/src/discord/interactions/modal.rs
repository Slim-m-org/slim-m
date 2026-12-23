// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's modal as a native form.

mod choice;

use serde_json::Value;
use slimm_discord::component::{ACTION_ROW, Component, LABEL, TEXT_DISPLAY, TEXT_INPUT};
use slimm_discord::error::FieldErrors;
use slimm_discord::ids::Snowflake;
use slimm_discord::interaction::Modal;
use slimm_discord::text::{to_native, with_standard_emoji};

use crate::components::form::{
    FieldKind, Form, FormField, FormText, MAX_FIELD_CHARS, MAX_LABEL_CHARS, MAX_PIECES,
    MAX_SMALL_TEXT_CHARS, MAX_TEXT_CHARS,
};
use crate::discord::compose::native_names;
use crate::discord::view::View;
use crate::hidden_chars::{draws_nothing, plain_label};
use crate::ids::UserId;

const TITLE_MAX: usize = 45;
const LONG_TEXT: u8 = 2;
const IN_ROW_MAX: usize = 5;

fn cut(text: &str, most: usize) -> String {
    text.chars().take(most).collect()
}

fn cut_line(text: &str, most: usize) -> String {
    cut(&plain_label(&with_standard_emoji(text)), most)
}

/// A small text on a field, or none when there is nothing to see.
fn small(text: Option<&str>) -> Option<String> {
    let text = text.filter(|text| !draws_nothing(text))?;
    let line = cut_line(text, MAX_SMALL_TEXT_CHARS);
    (!draws_nothing(&line)).then_some(line)
}

/// The people, roles and channels in it are still named by Discord's numbers, also in its texts:
/// see [`to_native_ids`].
pub(crate) fn form(modal: &Modal) -> Result<Form, FieldErrors> {
    let mut wrong = FieldErrors::default();
    wrong.length("custom_id", &modal.custom_id, 1, 100);
    wrong.length("title", &modal.title, 1, TITLE_MAX);
    let (mut fields, mut texts) = (Vec::new(), Vec::new());
    for (number, one) in modal.components.iter().enumerate() {
        let at = format!("components.{number}");
        match one.kind {
            ACTION_ROW => {
                if !(1..=IN_ROW_MAX).contains(&one.components.len()) {
                    let said = "Must be between 1 and 5 in length.";
                    wrong.add(&format!("{at}.components"), "BASE_TYPE_BAD_LENGTH", said);
                }
                for (number, input) in one.components.iter().enumerate() {
                    let at = format!("{at}.components.{number}");
                    if input.kind == TEXT_INPUT {
                        fields.push(field((one, input), (&at, &at), &mut wrong));
                    } else {
                        let said = "Value of field \"type\" must be one of (4,).";
                        wrong.add(&format!("{at}.type"), "UNION_TYPE_CHOICES", said);
                    }
                }
            }
            LABEL => match one.component.as_deref() {
                Some(input) => {
                    let inside = format!("{at}.component");
                    fields.push(field((one, input), (&at, &inside), &mut wrong));
                }
                None => wrong.required(&format!("{at}.component")),
            },
            TEXT_DISPLAY => {
                let text = one.content.as_deref().unwrap_or("");
                wrong.length(&format!("{at}.content"), text, 1, MAX_TEXT_CHARS);
                texts.push(FormText {
                    at: fields.len(),
                    text: text.to_owned(),
                });
            }
            _ => {
                let said = "Value of field \"type\" must be one of (1, 10, 18).";
                wrong.add(&format!("{at}.type"), "UNION_TYPE_CHOICES", said);
            }
        }
    }
    if fields.is_empty() {
        let said = "A form on this server needs something to fill in.";
        wrong.add("components", "BASE_TYPE_BAD_LENGTH", said);
    } else if fields.len() + texts.len() > MAX_PIECES {
        let said = "Must be between 1 and 40 in length.";
        wrong.add("components", "BASE_TYPE_BAD_LENGTH", said);
    }
    let form = Form {
        custom_id: modal.custom_id.clone(),
        title: cut_line(&modal.title, TITLE_MAX),
        submit_label: None,
        fields,
        texts,
    };
    // Before anything in it is looked up.
    if let Err(said) = form.fits_together() {
        wrong.add("components", "BASE_TYPE_BAD_LENGTH", said);
    }
    wrong.done()?;
    Ok(form)
}

/// `around` is the row or label that holds the input, and `outside` its place; a label brings the
/// text.
fn field(
    (around, input): (&Component, &Component),
    (outside, at): (&str, &str),
    wrong: &mut FieldErrors,
) -> FormField {
    let label = around.label.as_ref().or(input.label.as_ref());
    if label.is_none_or(|label| label.trim().is_empty()) {
        wrong.required(&format!("{outside}.label"));
    }
    let custom_id = input.custom_id.clone().unwrap_or_default();
    wrong.length(&format!("{at}.custom_id"), &custom_id, 1, 100);
    let described = around.extra.get("description").and_then(Value::as_str);
    let mut field = FormField {
        custom_id,
        label: cut_line(label.map_or("", String::as_str), MAX_LABEL_CHARS),
        description: small(described),
        placeholder: small(input.placeholder.as_deref()),
        required: input.required.unwrap_or(true),
        ..FormField::default()
    };
    match input.kind {
        TEXT_INPUT => text(input, &mut field),
        _ => choice::fill(input, at, &mut field, wrong),
    }
    field
}

fn text(input: &Component, field: &mut FormField) {
    let length = |given: Option<i64>| given.and_then(|given| usize::try_from(given).ok());
    let most = length(input.max_length).unwrap_or(MAX_FIELD_CHARS);
    field.max_length = most.clamp(1, MAX_FIELD_CHARS);
    field.min_length = length(input.min_length).unwrap_or(0).min(field.max_length);
    field.multiline = input.style == Some(LONG_TEXT);
    let filled = |text: &&str| !draws_nothing(text);
    let value = input.value.as_deref().filter(filled);
    field.value = value.map(|text| cut(text, field.max_length));
    // An app that knows no descriptions shows this one.
    if field.placeholder.is_none() {
        field.placeholder.clone_from(&field.description);
    }
}

/// Puts this server's own ids in place of Discord's numbers. What the bot is not shown is left out
/// of what is chosen from the start.
pub(crate) async fn to_native_ids(view: &View, form: &mut Form) -> anyhow::Result<()> {
    let texts: Vec<&str> = form.texts.iter().map(|one| one.text.as_str()).collect();
    let names = native_names(view, &texts).await?;
    for one in &mut form.texts {
        let text = with_standard_emoji(&to_native(&one.text, &names, None));
        one.text = cut(&text, MAX_TEXT_CHARS);
    }
    // What draws nothing here, such as a text of invisible signs, is no text to the app.
    form.texts.retain(|one| !draws_nothing(&one.text));
    for field in &mut form.fields {
        let mut found = Vec::new();
        for id in &field.default_values {
            let Some(id) = Snowflake::parse(id) else {
                continue;
            };
            let native = native_id(view, field.kind, id).await?;
            found.extend(native.filter(|native| !found.contains(native)));
        }
        field.default_values = found;
    }
    Ok(())
}

async fn native_id(view: &View, kind: FieldKind, id: Snowflake) -> anyhow::Result<Option<String>> {
    let ids = view.ids();
    if matches!(kind, FieldKind::People | FieldKind::PeopleAndRoles)
        && let Some(UserId(user)) = ids.find_user(id).await?
    {
        return Ok(Some(user.to_string()));
    }
    if matches!(kind, FieldKind::Roles | FieldKind::PeopleAndRoles) {
        let role = ids.find_role(id).await?;
        return Ok(role.map(|role| role.0.to_string()));
    }
    if kind == FieldKind::Channels {
        if let Some(category) = view.category_at(id).await? {
            return Ok(Some(category.id.0.to_string()));
        }
        let channel = ids.find_channel(id).await?;
        return Ok(channel.map(|channel| channel.0.to_string()));
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::components::form::ChannelKind;
    use serde_json::json;

    fn made(components: Value) -> Result<Form, Value> {
        let modal = json!({"custom_id": "m", "title": "Feedback", "components": components});
        let form = form(&serde_json::from_value(modal).unwrap());
        form.map_err(|wrong| serde_json::to_value(wrong.into_body()).unwrap()["errors"].clone())
    }

    fn one(component: Value) -> Result<FormField, Value> {
        let form = made(json!([{"type": 18, "label": "L", "component": component}]));
        form.map(|mut form| form.fields.remove(0))
    }

    #[test]
    fn what_is_chosen_from_the_start_is_bounded_in_all() {
        let user = |n: usize| json!({"id": (1000 + n).to_string(), "type": "user"});
        let chosen: Vec<_> = (0..25).map(user).collect();
        let menus = |count: usize| {
            let menu = |n: usize| {
                let menu = json!({"type": 5, "custom_id": format!("m{n}"), "max_values": 25,
                    "default_values": chosen});
                json!({"type": 18, "label": "L", "component": menu})
            };
            made((0..count).map(menu).collect())
        };
        assert_eq!((menus(10).is_ok(), menus(11).is_ok()), (true, false));
    }

    #[test]
    fn both_layouts_become_fields() {
        let form = made(json!([
            {"type": 10, "content": "Hello"},
            {"type": 1, "components": [
                {"type": 4, "custom_id": "a", "label": "Name", "style": 1, "max_length": 5000}]},
            {"type": 10, "content": "Then"},
            {"type": 18, "label": "Why", "description": "In a few words", "component":
                {"type": 4, "custom_id": "b", "style": 2, "required": false, "min_length": 3}},
        ]))
        .unwrap();
        let [name, why] = form.fields.as_slice() else {
            panic!("two fields");
        };
        assert_eq!(
            (name.label.as_str(), name.max_length),
            ("Name", MAX_FIELD_CHARS)
        );
        assert!(why.multiline && !why.required && why.min_length == 3);
        assert_eq!(why.description.as_deref(), Some("In a few words"));
        assert_eq!(why.placeholder, why.description, "for an older app");
        let places: Vec<_> = form.texts.iter().map(|one| one.at).collect();
        assert_eq!(places, [0, 1]);
    }

    #[test]
    fn a_menu_becomes_its_own_kind_with_numbers_that_hold() {
        let options = json!([
            {"label": ":tada: A", "value": "a", "default": true},
            {"label": "x".repeat(100), "value": "b", "default": true, "description": null},
        ]);
        let menu = json!({"type": 3, "custom_id": "x", "options": options, "placeholder": "Pick",
            "max_values": 25, "min_values": null, "disabled": false, "channel_types": []});
        let menu = one(menu).unwrap();
        assert_eq!((menu.kind, menu.min_values), (FieldKind::Select, Some(1)));
        assert_eq!(menu.max_values, Some(2), "no more than there are");
        assert_eq!(menu.options[0].label, "\u{1f389} A");
        assert_eq!(menu.options[1].label.len(), 100);
        let radio = one(json!({"type": 21, "custom_id": "x", "options": options})).unwrap();
        let chosen: Vec<_> = radio.options.iter().map(|option| option.default).collect();
        assert_eq!((radio.kind, chosen), (FieldKind::Radio, vec![true, false]));
        let group = json!({"type": 22, "custom_id": "x", "options": options, "required": false});
        let group = one(group).unwrap();
        assert_eq!((group.min_values, group.max_values), (Some(0), Some(2)));
        let ticked = one(json!({"type": 23, "custom_id": "x", "default": true})).unwrap();
        assert!(ticked.checked && ticked.kind == FieldKind::Checkbox);
    }

    #[test]
    fn a_channel_menu_takes_the_kinds_there_are() {
        let of = |types: Value| {
            let menu = json!({"type": 8, "custom_id": "x", "channel_types": types,
                "default_values": [{"id": "5", "type": "channel"}, {"id": "6", "type": "channel"}]});
            one(menu).map(|field| (field.channel_kinds, field.default_values))
        };
        let (kinds, chosen) = of(json!([0, 5, 12])).unwrap();
        let expected = [
            ChannelKind::Text,
            ChannelKind::Canvas,
            ChannelKind::PrivateThread,
        ];
        assert_eq!((kinds.as_slice(), chosen.len()), (expected.as_slice(), 1));
        assert!(of(Value::Null).unwrap().0.is_empty());
        let wrong = of(json!([13])).unwrap_err();
        let place = &wrong["components"]["0"]["component"]["channel_types"];
        assert!(place["_errors"].is_array(), "{wrong}");
    }

    #[test]
    fn what_a_form_cannot_show_is_refused_at_its_place() {
        assert!(made(json!([])).is_err());
        assert!(made(json!([{"type": 10, "content": "only"}])).is_err());
        let twice = json!([{"label": "a", "value": "v"}, {"label": "b", "value": "v"}]);
        for (why, component) in [
            ("no options", json!({"type": 3, "custom_id": "x"})),
            (
                "one option",
                json!({"type": 21, "custom_id": "x", "options": [{"label": "a", "value": "v"}]}),
            ),
            (
                "the same twice",
                json!({"type": 22, "custom_id": "x", "options": twice}),
            ),
            (
                "disabled",
                json!({"type": 5, "custom_id": "x", "disabled": true}),
            ),
            ("a button", json!({"type": 2, "custom_id": "x", "style": 1})),
            ("no name", json!({"type": 6})),
        ] {
            let wrong = one(component).unwrap_err();
            assert!(
                wrong["components"]["0"]["component"].is_object(),
                "{why}: {wrong}"
            );
        }
        let wrong = one(json!({"type": 28, "custom_id": "x"})).unwrap_err();
        assert!(wrong.to_string().contains("colour picker"), "{wrong}");
    }
}
