// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's rules for a command's name, options and choices.

use serde_json::Value;

use super::{CHAT, Choice, CommandBody, CommandOption, MESSAGE, WHOLE_MAX, option};
use crate::error::FieldErrors;

const MAX_OPTIONS: usize = 25;
const MAX_CHOICES: usize = 25;
const MAX_TEXT: i64 = 6000;
/// The highest place a command can be used in, and the highest way to install its app.
pub(super) const CONTEXTS: u64 = 2;
pub(super) const INTEGRATION_TYPES: u64 = 1;

/// Everything wrong with `body`, addressed below `at` ("" for a single command, "3" in a bulk list).
pub fn validate(body: &CommandBody, at: &str, errors: &mut FieldErrors) {
    let place = |field: &str| join(at, field);
    let kind = body.kind.unwrap_or(CHAT);
    if !(CHAT..=MESSAGE).contains(&kind) {
        errors.add(
            &place("type"),
            "BASE_TYPE_CHOICES",
            "Value must be one of {1, 2, 3}.",
        );
    }
    match body.name.as_deref() {
        None => errors.required(&place("name")),
        Some(name) if kind == CHAT => slash_name(name, &place("name"), errors),
        Some(name) => errors.length(&place("name"), name, 1, 32),
    }
    let description = body.description.as_deref().unwrap_or_default();
    if kind == CHAT {
        errors.length(&place("description"), description, 1, 100);
    } else if !description.is_empty() {
        errors.add(
            &place("description"),
            "APPLICATION_COMMAND_CONTEXT_MENU_DESCRIPTION_INVALID",
            "Context menu commands cannot have description",
        );
    }
    check_places(&body.contexts, CONTEXTS, &place("contexts"), errors);
    let at_types = place("integration_types");
    check_places(
        &body.integration_types,
        INTEGRATION_TYPES,
        &at_types,
        errors,
    );
    let options = body.options.as_deref().unwrap_or_default();
    if kind != CHAT && !options.is_empty() {
        errors.add(
            &place("options"),
            "APPLICATION_COMMAND_CONTEXT_MENU_OPTIONS_INVALID",
            "Context menu commands cannot have options",
        );
        return;
    }
    check_options(options, &place("options"), 0, errors);
}

pub(super) fn join(at: &str, field: &str) -> String {
    if at.is_empty() {
        field.to_owned()
    } else {
        format!("{at}.{field}")
    }
}

pub(super) fn is_place(sent: &Value, most: u64) -> bool {
    sent.as_u64().is_some_and(|place| place <= most)
}

fn check_places(sent: &Option<Value>, most: u64, at: &str, errors: &mut FieldErrors) {
    let list = match sent {
        None => return,
        Some(Value::Array(list)) => list,
        Some(_) => {
            let said = "Only iterables may be used in a ListType";
            return errors.add(at, "LIST_TYPE_CONVERT", said);
        }
    };
    let wrong = |place: &(usize, &Value)| !is_place(place.1, most);
    for (index, _) in list.iter().enumerate().filter(wrong).take(MAX_OPTIONS) {
        let known: Vec<_> = (0..=most).map(|place| place.to_string()).collect();
        errors.add(
            &join(at, &index.to_string()),
            "BASE_TYPE_CHOICES",
            format!("Value must be one of {{{}}}.", known.join(", ")),
        );
    }
}

fn slash_name(name: &str, at: &str, errors: &mut FieldErrors) {
    let fits =
        |c: char| (c.is_alphanumeric() && !c.is_uppercase()) || matches!(c, '-' | '_' | '\'');
    if !(1..=32).contains(&name.chars().count()) {
        errors.length(at, name, 1, 32);
    } else if !name.chars().all(fits) {
        errors.add(
            at,
            "APPLICATION_COMMAND_INVALID_NAME",
            "Command name is invalid",
        );
    }
}

fn check_options(options: &[CommandOption], at: &str, depth: u8, errors: &mut FieldErrors) {
    if options.len() > MAX_OPTIONS {
        errors.add(at, "BASE_TYPE_MAX_LENGTH", "Must be 25 or fewer in length.");
    }
    let mut optional_seen = false;
    for (index, one) in options.iter().enumerate() {
        let here = join(at, &index.to_string());
        slash_name(&one.name, &join(&here, "name"), errors);
        errors.length(&join(&here, "description"), &one.description, 1, 100);
        if options[..index]
            .iter()
            .any(|before| before.name == one.name)
        {
            errors.add(
                &join(&here, "name"),
                "APPLICATION_COMMAND_OPTIONS_NAME_ALREADY_EXISTS",
                "Option name already exists",
            );
        }
        if one.required && optional_seen {
            errors.add(
                &here,
                "APPLICATION_COMMAND_OPTIONS_REQUIRED_INVALID",
                "Required options must be placed before non-required options",
            );
        }
        optional_seen |= !one.required;
        check_kind(one, options, &here, depth, errors);
    }
}

fn check_kind(
    one: &CommandOption,
    beside: &[CommandOption],
    at: &str,
    depth: u8,
    errors: &mut FieldErrors,
) {
    let nests = |kind: u8| (option::SUBCOMMAND..=option::SUBCOMMAND_GROUP).contains(&kind);
    let deepest = match one.kind {
        option::SUBCOMMAND_GROUP => 0,
        option::SUBCOMMAND => 1,
        _ => u8::MAX,
    };
    let known = (option::SUBCOMMAND..=option::ATTACHMENT).contains(&one.kind);
    if !known
        || depth > deepest
        || beside
            .iter()
            .any(|other| nests(other.kind) != nests(one.kind))
    {
        errors.add(
            &join(at, "type"),
            "APPLICATION_COMMAND_OPTIONS_TYPE_INVALID",
            "Sub-command and sub-command group option types are mutually exclusive to all other types",
        );
        return;
    }
    if nests(one.kind) {
        let below = if one.kind == option::SUBCOMMAND { 2 } else { 1 };
        check_options(&one.options, &join(at, "options"), below, errors);
        return;
    }
    check_choices(one, at, errors);
    for (field, bound) in [("min_value", &one.min_value), ("max_value", &one.max_value)] {
        if bound.as_ref().is_some_and(|bound| !bound.is_number()) {
            let said = "The value is not a number.";
            errors.add(&join(at, field), "NUMBER_TYPE_COERCE", said);
        }
    }
    for (field, length) in [
        ("min_length", one.min_length),
        ("max_length", one.max_length),
    ] {
        if length.is_some_and(|n| !(0..=MAX_TEXT).contains(&n)) {
            errors.add(
                &join(at, field),
                "NUMBER_TYPE_MAX",
                "int value should be less than or equal to 6000.",
            );
        }
    }
}

fn check_choices(one: &CommandOption, at: &str, errors: &mut FieldErrors) {
    let takes = matches!(one.kind, option::STRING | option::INTEGER | option::NUMBER);
    if one.autocomplete && (!takes || !one.choices.is_empty()) {
        errors.add(
            &join(at, "autocomplete"),
            "APPLICATION_COMMAND_OPTIONS_AUTOCOMPLETE_INVALID",
            "Autocomplete is only for text and number options without choices",
        );
    }
    let at = join(at, "choices");
    if !one.choices.is_empty() && !takes {
        errors.add(
            &at,
            "APPLICATION_COMMAND_OPTIONS_CHOICES_INVALID",
            "This option type cannot have choices",
        );
    }
    if one.choices.len() > MAX_CHOICES {
        errors.add(
            &at,
            "BASE_TYPE_MAX_LENGTH",
            "Must be 25 or fewer in length.",
        );
    }
    for (index, choice) in one.choices.iter().enumerate() {
        let here = join(&at, &index.to_string());
        errors.length(&join(&here, "name"), &choice.name, 1, 100);
        if !fits_kind(choice, one.kind) {
            errors.add(
                &join(&here, "value"),
                "BASE_TYPE_BAD_TYPE",
                "The value does not fit the option type",
            );
        }
    }
}

pub(super) fn fits_kind(choice: &Choice, kind: u8) -> bool {
    match &choice.value {
        Value::String(text) => kind == option::STRING && text.chars().count() <= 100,
        Value::Number(number) => {
            let whole = number.as_i64().map(i64::unsigned_abs);
            kind == option::NUMBER
                || (kind == option::INTEGER && whole.is_some_and(|whole| whole <= WHOLE_MAX))
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn wrong(body: Value) -> String {
        let mut errors = FieldErrors::default();
        validate(&serde_json::from_value(body).unwrap(), "", &mut errors);
        errors.done().map_or_else(
            |errors| serde_json::to_string(&errors.into_body().errors).unwrap(),
            |()| String::new(),
        )
    }

    #[test]
    fn real_commands_pass() {
        assert_eq!(wrong(json!({"name": "ping", "description": "Pong"})), "");
        assert_eq!(wrong(json!({"name": "\u{e9}cho", "description": "d"})), "");
        assert_eq!(wrong(json!({"name": "Report User", "type": 2})), "");
        let nested = json!({"name": "role", "description": "d", "options": [
            {"type": 2, "name": "edit", "description": "d", "options": [
                {"type": 1, "name": "add", "description": "d", "options": [
                    {"type": 6, "name": "who", "description": "d", "required": true},
                    {"type": 4, "name": "days", "description": "d", "choices": [{"name": "one", "value": 1}]},
                ]},
            ]},
            {"type": 1, "name": "list", "description": "d"},
        ]});
        assert_eq!(wrong(nested), "");
    }

    #[test]
    fn each_mistake_names_its_field() {
        assert!(wrong(json!({"description": "d"})).contains("\"name\""));
        assert!(wrong(json!({"name": "Ping", "description": "d"})).contains("INVALID_NAME"));
        assert!(wrong(json!({"name": "a b", "description": "d"})).contains("INVALID_NAME"));
        assert!(wrong(json!({"name": "x"})).contains("\"description\""));
        assert!(
            wrong(json!({"name": "x", "type": 2, "description": "d"})).contains("CONTEXT_MENU")
        );
        let options =
            |list: Value| wrong(json!({"name": "x", "description": "d", "options": list}));
        let option = |kind: u8, name: &str, required: bool| json!({"type": kind, "name": name, "description": "d", "required": required});
        assert!(
            options(json!([option(3, "a", false), option(3, "b", true)]))
                .contains("REQUIRED_INVALID")
        );
        assert!(
            options(json!([option(3, "a", true), option(3, "a", true)])).contains("ALREADY_EXISTS")
        );
        assert!(
            options(json!([option(1, "a", false), option(3, "b", false)])).contains("TYPE_INVALID")
        );
        assert!(options(json!([option(12, "a", false)])).contains("TYPE_INVALID"));
        let mut choice = option(4, "a", false);
        choice["choices"] = json!([{"name": "one", "value": "1"}]);
        assert!(options(json!([choice])).contains("BASE_TYPE_BAD_TYPE"));
        for (value, fits) in [
            (9_007_199_254_740_991_i64, true),
            (-9_007_199_254_740_992, false),
        ] {
            choice["choices"][0]["value"] = json!(value);
            assert_eq!(options(json!([choice])).is_empty(), fits, "{value}");
        }
    }

    #[test]
    fn places_and_bounds_are_numbers() {
        let with = |field: &str, value: Value| {
            wrong(json!({"name": "x", "description": "d", field: value}))
        };
        for (field, most) in [("contexts", 2), ("integration_types", 1)] {
            assert_eq!(with(field, json!((0..=most).collect::<Vec<_>>())), "");
            assert_eq!(with(field, Value::Null), "");
            for bad in [json!(["x"]), json!([1.5]), json!([most + 1]), json!([-1])] {
                let said = with(field, bad);
                assert!(said.contains(field) && said.contains("\"0\""), "{said}");
            }
            assert!(with(field, json!("0")).contains("LIST_TYPE_CONVERT"));
        }
        for field in ["min_value", "max_value"] {
            let mut option = json!({"type": 4, "name": "n", "description": "d"});
            for (value, fits) in [(json!(5), true), (json!("x"), false), (json!({}), false)] {
                option[field] = value;
                assert_eq!(!with("options", json!([option])).contains(field), fits);
            }
        }
    }
}
