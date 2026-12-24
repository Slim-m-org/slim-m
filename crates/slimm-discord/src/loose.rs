// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Values in another JSON type than their field, read the way Discord reads them (tried
//! against it on 2026-12-22): text takes whole numbers and booleans, numbers take text that
//! spells one, booleans take `"true"` and (2026-12-24) 1 and 0. Bots send all of these without noticing.

use serde::de::{DeserializeOwned, Error};
use serde::{Deserialize, Deserializer};
use serde_json::Value;

type Read<T, E> = Result<Option<T>, E>;

pub fn maybe_text<'de, D: Deserializer<'de>>(from: D) -> Read<String, D::Error> {
    match Value::deserialize(from)? {
        Value::Null => Ok(None),
        Value::String(text) => Ok(Some(text)),
        Value::Bool(true) => Ok(Some("True".to_owned())),
        Value::Bool(false) => Ok(Some("False".to_owned())),
        Value::Number(number) if !number.is_f64() => Ok(Some(number.to_string())),
        other => Err(D::Error::custom(format!("{} is not text", kind(&other)))),
    }
}

pub(crate) fn text<'de, D: Deserializer<'de>>(from: D) -> Result<String, D::Error> {
    maybe_text(from).map(Option::unwrap_or_default)
}

pub fn maybe_number<'de, D, T>(from: D) -> Read<T, D::Error>
where
    D: Deserializer<'de>,
    T: TryFrom<i64>,
{
    let sent = Value::deserialize(from)?;
    if sent.is_null() {
        return Ok(None);
    }
    let number = whole(&sent).and_then(|number| T::try_from(number).ok());
    let number =
        number.ok_or_else(|| D::Error::custom(format!("{} is not a number here", kind(&sent))))?;
    Ok(Some(number))
}

/// A large part of a body, read into a `Value` first. Bodies come as bytes, as text and inside
/// other bodies, and the code that reads such a part would be in the binary once for each.
pub fn nested<'de, D, T>(from: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: DeserializeOwned,
{
    serde_json::from_value(Value::deserialize(from)?).map_err(D::Error::custom)
}

/// A number of a channel, whose decimals are cut off: a bot that divides milliseconds sends 0.005
/// for a slow mode, and Discord takes it for 0.
pub fn cut_number<'de, D: Deserializer<'de>>(from: D) -> Read<i64, D::Error> {
    let sent = Value::deserialize(from)?;
    let cut = sent.as_f64().filter(|number| number.fract() != 0.0);
    maybe_number(cut.map_or(sent, |number| Value::from(number.trunc() as i64)))
        .map_err(D::Error::custom)
}

/// What was sent, for the answer: its type only, as the value may be as long as a request.
fn kind(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "a boolean",
        Value::Number(_) => "this number",
        Value::String(_) => "this text",
        Value::Array(_) => "a list",
        Value::Object(_) => "an object",
    }
}

/// A whole number, however it is written.
pub(crate) fn whole(value: &Value) -> Option<i64> {
    const EXACT: f64 = (1_i64 << 53) as f64;
    match value {
        Value::String(text) => text.trim().parse().ok(),
        Value::Number(number) => number.as_i64().or_else(|| {
            let number = number.as_f64()?;
            (number.fract() == 0.0 && number.abs() <= EXACT).then_some(number as i64)
        }),
        _ => None,
    }
}

pub fn maybe_flag<'de, D: Deserializer<'de>>(from: D) -> Read<bool, D::Error> {
    match Value::deserialize(from)? {
        Value::Null => Ok(None),
        Value::Bool(flag) => Ok(Some(flag)),
        Value::String(text) if text.eq_ignore_ascii_case("true") => Ok(Some(true)),
        Value::String(text) if text.eq_ignore_ascii_case("false") => Ok(Some(false)),
        Value::Number(number) if number.as_i64() == Some(1) => Ok(Some(true)),
        Value::Number(number) if number.as_i64() == Some(0) => Ok(Some(false)),
        other => Err(D::Error::custom(format!(
            "{} is neither yes nor no",
            kind(&other)
        ))),
    }
}

pub(crate) fn flag<'de, D: Deserializer<'de>>(from: D) -> Result<bool, D::Error> {
    maybe_flag(from).map(Option::unwrap_or_default)
}

#[cfg(test)]
mod tests {
    use crate::component::Component;
    use crate::embed::Embed;
    use serde_json::{Value, json};

    fn read<T: serde::de::DeserializeOwned>(sent: Value) -> Option<T> {
        serde_json::from_value(sent).ok()
    }

    #[test]
    fn an_embed_takes_numbers_for_text_and_text_for_numbers() {
        let embed: Embed = read(json!({
            "title": 5, "color": "65459",
            "fields": [{"name": 7, "value": true, "inline": "true"}, {"name": "a", "value": null}],
        }))
        .unwrap();
        assert_eq!(
            (embed.title.as_deref(), embed.color),
            (Some("5"), Some(65459))
        );
        let first = &embed.fields[0];
        assert_eq!(
            (first.name.as_deref(), first.value.as_deref(), first.inline),
            (Some("7"), Some("True"), true)
        );
        assert_eq!(embed.fields[1].value, None);
        assert!(read::<Embed>(json!({"title": 1.5})).is_none());
        assert!(read::<Embed>(json!({"color": "red"})).is_none());
    }

    #[test]
    fn yes_and_no_may_be_1_and_0_and_no_other_number() {
        let flag = |sent: Value| super::maybe_flag(sent).ok().flatten();
        assert_eq!(flag(json!(1)), Some(true));
        assert_eq!(flag(json!(0)), Some(false));
        assert_eq!(flag(json!(2)), None);
    }

    #[test]
    fn a_channel_cuts_decimals_off() {
        let cut = |sent: Value| super::cut_number(sent).ok();
        for (sent, read) in [
            (json!(0.005), Some(0)),
            (json!(5.0), Some(5)),
            (json!(5.7), Some(5)),
            (json!("5"), Some(5)),
            (Value::Null, None),
        ] {
            assert_eq!(cut(sent), Some(read));
        }
        assert_eq!(cut(json!("five")), None);
        assert_eq!(cut(json!([5])), None);
    }

    #[test]
    fn a_float_is_a_whole_number_only_where_floats_are_exact() {
        const EXACT: f64 = 9_007_199_254_740_992.0;
        assert_eq!(super::whole(&json!(5.0)), Some(5));
        assert_eq!(super::whole(&json!(-EXACT)), Some(-(1 << 53)));
        assert_eq!(super::whole(&json!(EXACT + 2.0)), None);
        assert_eq!(super::whole(&json!(1e300)), None);
        assert_eq!(super::whole(&json!(1.5)), None);
    }

    #[test]
    fn a_refusal_names_the_type_and_not_the_value() {
        let long = json!(["secret".repeat(1000)]);
        for sent in [
            json!({"title": long}),
            json!({"color": long}),
            json!({"color": "secret"}),
            json!({"fields": [{"inline": "secret"}]}),
        ] {
            let said = serde_json::from_value::<Embed>(sent).unwrap_err();
            let said = said.to_string();
            assert!(!said.contains("secret") && said.len() < 100, "{said}");
        }
    }

    #[test]
    fn a_control_takes_them_too_but_its_type_has_to_be_a_number() {
        let button: Component =
            read(json!({"type": 2, "style": "1", "label": 5, "custom_id": 7, "disabled": "false"}))
                .unwrap();
        assert_eq!(
            (
                button.style,
                button.label.as_deref(),
                button.custom_id.as_deref(),
                button.disabled
            ),
            (Some(1), Some("5"), Some("7"), false)
        );
        let menu: Component = read(json!({"type": 3, "min_values": 1.0,
            "options": [{"label": 1, "value": 2, "description": 3}]}))
        .unwrap();
        assert_eq!(menu.min_values, Some(1));
        assert_eq!(menu.options.unwrap()[0].value, "2");
        assert!(read::<Component>(json!({"type": "2"})).is_none());
    }
}
