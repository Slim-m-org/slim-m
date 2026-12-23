// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Numbers of a command that came as text, which Discord reads: JDA sends the places of a
//! command as `["0"]`, and bots that work there send `"5"` as a choice of a number.

use serde_json::Value;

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
}

fn loosen(one: &mut CommandOption) {
    one.options.iter_mut().for_each(loosen);
    if matches!(one.kind, option::INTEGER | option::NUMBER) {
        let choices = one.choices.iter_mut().map(|choice| &mut choice.value);
        let bounds = [&mut one.min_value, &mut one.max_value];
        choices
            .chain(bounds.into_iter().flatten())
            .for_each(to_number);
    }
}

/// The same for the choices a bot suggests while somebody types into an option of `kind`.
#[must_use]
pub fn suggested(kind: u8, mut choices: Vec<Choice>) -> Vec<Choice> {
    if matches!(kind, option::INTEGER | option::NUMBER) {
        let values = choices.iter_mut().map(|choice| &mut choice.value);
        values.for_each(to_number);
    }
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
