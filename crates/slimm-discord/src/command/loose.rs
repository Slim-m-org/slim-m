// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Numbers of a command that came as text, which Discord reads: JDA sends the places of a
//! command as `["0"]`, and bots that work there send `"5"` as a choice of a number.

use serde_json::Value;

use super::validate::{CONTEXTS, INTEGRATION_TYPES, fits_kind, is_place};
use super::{Choice, CommandBody, CommandOption, option};
use crate::loose::whole;

impl CommandBody {
    /// The body with every value in the type its field has.
    #[must_use]
    pub fn loosened(mut self) -> Self {
        for list in [&mut self.contexts, &mut self.integration_types] {
            if let Some(Value::Array(list)) = list {
                list.iter_mut().for_each(to_number);
            }
        }
        self.options.iter_mut().flatten().for_each(loosen);
        self
    }

    /// The body without what its check would refuse today, for one that was stored before.
    #[must_use]
    pub fn mended(self) -> Self {
        let mut body = self.loosened();
        for (list, most) in [
            (&mut body.contexts, CONTEXTS),
            (&mut body.integration_types, INTEGRATION_TYPES),
        ] {
            match list {
                Some(Value::Array(places)) => places.retain(|place| is_place(place, most)),
                _ => *list = None,
            }
        }
        body.options.iter_mut().flatten().for_each(mend);
        body
    }
}

fn mend(one: &mut CommandOption) {
    one.options.iter_mut().for_each(mend);
    let kind = one.kind;
    one.choices.retain(|choice| fits_kind(choice, kind));
    for bound in [&mut one.min_value, &mut one.max_value] {
        bound.take_if(|bound| !bound.is_number());
    }
}

fn loosen(one: &mut CommandOption) {
    one.options.iter_mut().for_each(loosen);
    if matches!(one.kind, option::INTEGER | option::NUMBER) {
        let choices = one.choices.iter_mut().map(|choice| &mut choice.value);
        let bounds = [&mut one.min_value, &mut one.max_value];
        choices
            .chain(bounds.into_iter().flatten())
            .for_each(to_number);
    } else {
        // Bounds mean nothing for the other kinds.
        (one.min_value, one.max_value) = (None, None);
    }
}

/// The same for the choices a bot suggests while somebody types into an option of `kind`,
/// without those that could not be its value.
#[must_use]
pub fn suggested(kind: u8, mut choices: Vec<Choice>) -> Vec<Choice> {
    if matches!(kind, option::INTEGER | option::NUMBER) {
        let values = choices.iter_mut().map(|choice| &mut choice.value);
        values.for_each(to_number);
    }
    choices.retain(|choice| fits_kind(choice, kind));
    choices
}

/// Leaves what is no number, for the check that names the field.
fn to_number(value: &mut Value) {
    let broken = || value.as_str()?.trim().parse::<f64>().ok();
    let number = match whole(value) {
        Some(number) => Value::from(number),
        None => broken().map_or(Value::Null, Value::from),
    };
    if number.is_number() {
        *value = number;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_stored_command_is_shown_without_what_is_wrong_in_it() {
        let stored = json!({"contexts": ["x", "0", 1.5, 9], "integration_types": "0", "options": [
            {"type": 1, "name": "sub", "description": "d", "options": [
                {"type": 4, "name": "n", "description": "d", "min_value": "x", "max_value": "7"},
                {"type": 3, "name": "t", "description": "d", "min_value": {"a": 1}}]}]});
        let stored: CommandBody = serde_json::from_value(stored).unwrap();
        let shown = stored.mended();
        assert_eq!(shown.contexts, Some(json!([0])));
        assert_eq!(shown.integration_types, None);
        let options = &shown.options.unwrap()[0].options;
        let bounds: Vec<_> = options
            .iter()
            .map(|o| (&o.min_value, &o.max_value))
            .collect();
        assert_eq!(bounds, [(&None, &Some(json!(7))), (&None, &None)]);
    }

    #[test]
    fn a_suggestion_of_another_kind_is_left_out() {
        let sent = |values: Value| {
            let choice = |value: &Value| Choice {
                name: "one".to_owned(),
                value: value.clone(),
                ..Choice::default()
            };
            values.as_array().unwrap().iter().map(choice).collect()
        };
        let kept = |kind: u8, values: Value| {
            let left = suggested(kind, sent(values)).into_iter();
            Value::from(left.map(|choice| choice.value).collect::<Vec<_>>())
        };
        let mixed = json!([
            "9007199254740993",
            "9007199254740991",
            "5.5",
            "inf",
            "word",
            true,
            null
        ]);
        assert_eq!(
            kept(option::INTEGER, mixed.clone()),
            json!([9_007_199_254_740_991_i64])
        );
        assert_eq!(
            kept(option::STRING, json!(["word", 5, true])),
            json!(["word"])
        );
        assert_eq!(
            kept(option::NUMBER, json!(["5.5", "inf", 2])),
            json!([5.5, 2])
        );
    }

    #[test]
    fn values_take_the_type_of_their_field() {
        let choice = |value: Value| json!([{"name": "one", "value": value}]);
        let option = |kind: u8, value: Value| json!({"type": kind, "name": "n", "description": "d", "choices": choice(value)});
        let body = json!({"contexts": ["0", 1], "integration_types": ["0"], "options": [
            {"type": 1, "name": "sub", "description": "d", "options": [
                option(4, json!("5")), option(4, json!(5.0)), option(10, json!("0.5")),
                option(4, json!("five")), option(10, json!("NaN")), option(3, json!(5))]}]});
        let body: CommandBody = serde_json::from_value(body).unwrap();
        let read = body.loosened();
        assert_eq!(read.contexts, Some(json!([0, 1])));
        assert_eq!(read.integration_types, Some(json!([0])));
        let options = &read.options.unwrap()[0].options;
        let values: Vec<_> = options.iter().map(|o| o.choices[0].value.clone()).collect();
        assert_eq!(
            values,
            [
                json!(5),
                json!(5),
                json!(0.5),
                json!("five"),
                json!("NaN"),
                json!(5)
            ]
        );
    }
}
