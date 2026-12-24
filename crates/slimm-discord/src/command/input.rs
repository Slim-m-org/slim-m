// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a person filled in, checked against the command's options.

use serde_json::Value;

use super::{Command, CommandOption, WHOLE_MAX, option};
use crate::ids::Snowflake;
use crate::interaction::OptionValue;

/// Why a call cannot be made, in words for the person who made it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refused(pub String);

fn refuse<T>(said: impl Into<String>) -> Result<T, Refused> {
    Err(Refused(said.into()))
}

/// Checks typed values as a client sends them. `partial` is for autocomplete,
/// where required options may still be missing and values half typed.
pub fn check(command: &Command, given: &[OptionValue], partial: bool) -> Result<(), Refused> {
    check_level(&command.options, given, partial)
}

fn check_level(
    wanted: &[CommandOption],
    given: &[OptionValue],
    partial: bool,
) -> Result<(), Refused> {
    let grouped = wanted.iter().any(|o| o.kind <= option::SUBCOMMAND_GROUP);
    if grouped && given.len() != 1 {
        return refuse("Pick one of the subcommands.");
    }
    for (index, one) in given.iter().enumerate() {
        let Some(spec) = wanted.iter().find(|o| o.name == one.name) else {
            return refuse(format!("There is no option called {}.", one.name));
        };
        if given[..index].iter().any(|before| before.name == one.name) {
            return refuse(format!("{} was given twice.", one.name));
        }
        if one.kind != spec.kind {
            return refuse(format!("{} has another type.", one.name));
        }
        if spec.kind <= option::SUBCOMMAND_GROUP {
            check_level(
                &spec.options,
                one.options.as_deref().unwrap_or_default(),
                partial,
            )?;
        } else if !(partial && one.focused) {
            check_value(spec, one.value.as_ref().unwrap_or(&Value::Null))?;
        }
    }
    let missing = wanted.iter().find(|spec| {
        spec.required
            && spec.kind > option::SUBCOMMAND_GROUP
            && !given.iter().any(|g| g.name == spec.name)
    });
    match missing {
        Some(spec) if !partial => refuse(format!("{} is missing.", spec.name)),
        _ => Ok(()),
    }
}

fn check_value(spec: &CommandOption, value: &Value) -> Result<(), Refused> {
    let name = &spec.name;
    let fits = match spec.kind {
        option::STRING => value.is_string(),
        option::INTEGER => value
            .as_i64()
            .is_some_and(|n| n.unsigned_abs() <= WHOLE_MAX),
        option::NUMBER => value.as_f64().is_some_and(f64::is_finite),
        option::BOOLEAN => value.is_boolean(),
        _ => value.as_str().and_then(Snowflake::parse).is_some(),
    };
    if !fits {
        return refuse(format!("{name} does not fit its type."));
    }
    if !spec.choices.is_empty() && !spec.choices.iter().any(|choice| &choice.value == value) {
        return refuse(format!("{name} must be one of its choices."));
    }
    if let Some(number) = value.as_f64() {
        let bound = |limit: &Option<Value>| limit.as_ref().and_then(Value::as_f64);
        if bound(&spec.min_value).is_some_and(|min| number < min) {
            return refuse(format!("{name} is too small."));
        }
        if bound(&spec.max_value).is_some_and(|max| number > max) {
            return refuse(format!("{name} is too large."));
        }
    }
    if let Some(text) = value.as_str().filter(|_| spec.kind == option::STRING) {
        let count = i64::try_from(text.chars().count()).unwrap_or(i64::MAX);
        if count < spec.min_length.unwrap_or(0) {
            return refuse(format!("{name} is too short."));
        }
        if count > spec.max_length.unwrap_or(6000) {
            return refuse(format!("{name} is too long."));
        }
    }
    Ok(())
}

/// A typed word as the option's value, for the kinds that need no lookup.
/// A choice may be typed by its shown name or by its value.
pub fn literal(spec: &CommandOption, text: &str) -> Result<Value, Refused> {
    let shown = |choice: &&super::Choice| {
        let value = choice
            .value
            .as_str()
            .map_or_else(|| choice.value.to_string(), str::to_owned);
        choice.name.eq_ignore_ascii_case(text) || value == text
    };
    if let Some(choice) = spec.choices.iter().find(shown) {
        return Ok(choice.value.clone());
    }
    let read = match spec.kind {
        option::STRING => Some(Value::from(text)),
        option::INTEGER => text.parse::<i64>().ok().map(Value::from),
        option::NUMBER => text.replace(',', ".").parse::<f64>().ok().map(Value::from),
        option::BOOLEAN => match text.to_ascii_lowercase().as_str() {
            "true" | "yes" | "on" => Some(Value::from(true)),
            "false" | "no" | "off" => Some(Value::from(false)),
            _ => None,
        },
        _ => None,
    };
    read.ok_or_else(|| Refused(format!("{} does not fit its type.", spec.name)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn command(options: Value) -> Command {
        serde_json::from_value(json!({"options": options})).unwrap()
    }

    fn given(options: Value) -> Vec<OptionValue> {
        serde_json::from_value(options).unwrap()
    }

    #[test]
    fn values_are_held_to_the_options() {
        let play = command(json!([
            {"type": 3, "name": "song", "required": true, "max_length": 5},
            {"type": 4, "name": "volume", "min_value": 0, "max_value": 10},
        ]));
        let ask = |options| check(&play, &given(options), false).map_err(|r| r.0);
        assert!(ask(json!([{"name": "song", "type": 3, "value": "abc"}, {"name": "volume", "type": 4, "value": 5}])).is_ok());
        assert_eq!(ask(json!([])).unwrap_err(), "song is missing.");
        assert_eq!(
            ask(json!([{"name": "song", "type": 3, "value": "abcdef"}])).unwrap_err(),
            "song is too long."
        );
        assert!(ask(json!([{"name": "song", "type": 4, "value": 1}])).is_err());
        assert!(ask(json!([{"name": "song", "type": 3, "value": "a"}, {"name": "volume", "type": 4, "value": 11}])).is_err());
        assert!(ask(json!([{"name": "other", "type": 3, "value": "a"}])).is_err());
        assert!(
            check(
                &play,
                &given(json!([{"name": "volume", "type": 4, "value": "1x", "focused": true}])),
                true
            )
            .is_ok()
        );
    }

    #[test]
    fn a_subcommand_is_checked_inside() {
        let role = command(
            json!([{"type": 1, "name": "add", "options": [{"type": 6, "name": "who", "required": true}]}]),
        );
        let ask = |options| check(&role, &given(options), false);
        assert!(ask(json!([{"name": "add", "type": 1, "options": [{"name": "who", "type": 6, "value": "12"}]}])).is_ok());
        assert!(ask(json!([{"name": "add", "type": 1}])).is_err());
        assert!(ask(json!([])).is_err());
    }

    #[test]
    fn words_become_values() {
        let spec = |v| serde_json::from_value::<CommandOption>(v).unwrap();
        assert_eq!(
            literal(&spec(json!({"type": 4, "name": "n"})), "-3"),
            Ok(json!(-3))
        );
        assert_eq!(
            literal(&spec(json!({"type": 5, "name": "b"})), "Yes"),
            Ok(json!(true))
        );
        assert!(literal(&spec(json!({"type": 4, "name": "n"})), "x").is_err());
        let choice =
            spec(json!({"type": 4, "name": "n", "choices": [{"name": "One day", "value": 86400}]}));
        assert_eq!(literal(&choice, "one day"), Ok(json!(86400)));
    }
}
