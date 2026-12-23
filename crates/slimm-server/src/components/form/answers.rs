// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a person answered in a form, held against what the bot asked.

use std::collections::{BTreeMap, HashSet};

use serde::{Deserialize, Serialize};

use super::{FieldKind, Form, FormField, MAX_CHOSEN_IDS, MAX_TYPED_CHARS};

/// Said to an app that sends a text for a field that is no text.
pub const UPDATE_THE_APP: &str = "this form has a field your app cannot show, so update the app";
/// What is chosen in a checkbox that is ticked.
pub(super) const TICKED: &str = "true";

/// By the field's `custom_id`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Answers {
    pub fields: BTreeMap<String, String>,
    /// What was chosen in the fields that are not texts. A field that is not named here was not
    /// touched, and keeps what the bot chose from the start.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub choices: BTreeMap<String, Vec<String>>,
}

impl Form {
    /// The member's answers as the bot receives them: every field present, an unanswered optional
    /// one as empty text or no choice. `Err` is the wire-facing text. Whether chosen people, roles,
    /// channels and files are there is for the caller to look up.
    pub fn check_answers(
        &self,
        mut given: Answers,
        hidden: fn(char) -> bool,
    ) -> Result<Answers, &'static str> {
        let mut answers = Answers::default();
        let (mut typed, mut ids) = (0, 0);
        for field in &self.fields {
            let id = &field.custom_id;
            let text = given.fields.remove(id).unwrap_or_default();
            if field.kind.is_text() {
                let text = field.check_text(&text, hidden)?;
                typed += text.chars().count();
                if typed > MAX_TYPED_CHARS {
                    return Err("a form takes at most 40000 characters in all its fields together");
                }
                answers.fields.insert(id.clone(), text);
                continue;
            }
            // An older app sends the empty text field it drew.
            if !text.trim().is_empty() {
                return Err(UPDATE_THE_APP);
            }
            let chosen = given.choices.remove(id);
            let chosen = chosen.unwrap_or_else(|| field.chosen_at_first());
            let chosen = field.check_choice(chosen)?;
            ids += if field.kind.is_looked_up() {
                chosen.len()
            } else {
                0
            };
            if ids > MAX_CHOSEN_IDS {
                return Err("a form takes at most 250 people, roles, channels and files together");
            }
            answers.choices.insert(id.clone(), chosen);
        }
        if !given.fields.is_empty() || !given.choices.is_empty() {
            return Err("an answer names a field the form does not have");
        }
        Ok(answers)
    }
}

const LEFT_EMPTY: &str = "a required field was left empty";

impl FormField {
    fn check_text(&self, text: &str, hidden: fn(char) -> bool) -> Result<String, &'static str> {
        let text = match self.multiline {
            true => text.trim_end(),
            false => text.trim(),
        };
        let is_empty = text.trim().is_empty();
        if self.required && is_empty {
            return Err(LEFT_EMPTY);
        }
        let length = text.chars().count();
        if length > self.max_length {
            return Err("a field's answer is too long");
        }
        if !is_empty && length < self.min_length {
            return Err("a field's answer is too short");
        }
        if self.holds_hidden(text, hidden) {
            return Err("a field's answer holds invisible characters");
        }
        Ok(text.to_owned())
    }

    fn check_choice(&self, mut chosen: Vec<String>) -> Result<Vec<String>, &'static str> {
        const NOT_OFFERED: &str = "a field's answer is not one of its choices";
        let most = usize::from(self.max_values.unwrap_or(1));
        // First, so that nothing is looked up for a list without end.
        if chosen.len() > most {
            return Err("a field has too many choices");
        }
        if chosen.is_empty() {
            return match self.required {
                true => Err(LEFT_EMPTY),
                false => Ok(chosen),
            };
        }
        if chosen.len() < usize::from(self.min_values.unwrap_or(1)) {
            return Err("a field has too few choices");
        }
        for one in &mut chosen {
            match self.kind {
                FieldKind::Checkbox if one == TICKED => {}
                FieldKind::Checkbox | FieldKind::Text => return Err(NOT_OFFERED),
                FieldKind::Select | FieldKind::Radio | FieldKind::Checkboxes => {
                    if !self.options.iter().any(|option| option.value == *one) {
                        return Err(NOT_OFFERED);
                    }
                }
                // One spelling, so that the same twice is found out.
                FieldKind::Files => one.make_ascii_lowercase(),
                _ => {
                    let id = uuid::Uuid::parse_str(one).map_err(|_| NOT_OFFERED)?;
                    *one = id.to_string();
                }
            }
        }
        let distinct: HashSet<_> = chosen.iter().collect();
        match distinct.len() == chosen.len() {
            true => Ok(chosen),
            false => Err("a field names the same choice twice"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::super::validate;
    use super::*;
    use serde_json::{Value, json};

    fn invisible(c: char) -> bool {
        c.is_control() || c == '\u{202E}'
    }

    fn form(fields: Value) -> Form {
        let form = json!({"custom_id": "survey", "title": "Remind me", "fields": fields});
        let mut form = serde_json::from_value(form).unwrap();
        validate(&mut form, invisible).unwrap();
        form
    }

    fn check(form: &Form, given: Value) -> Result<Value, &'static str> {
        let given = serde_json::from_value(given).unwrap();
        let answers = form.check_answers(given, invisible)?;
        Ok(serde_json::to_value(answers).unwrap())
    }

    fn texts() -> Form {
        form(json!([
            {"custom_id": "what", "label": "What", "max_length": 10, "min_length": 2},
            {"custom_id": "note", "label": "Note", "max_length": 10, "min_length": 2,
                "multiline": true, "required": false},
        ]))
    }

    #[test]
    fn texts_are_checked_against_each_field() {
        let form = texts();
        for (why, given) in [
            ("blank required", json!({"what": "  "})),
            ("missing required", json!({"note": "note"})),
            ("too long", json!({"what": "12345678901"})),
            ("too short", json!({"what": "1"})),
            ("invisible", json!({"what": "a\u{202E}b"})),
            ("newline in a single line", json!({"what": "a\nb"})),
            ("unknown field", json!({"what": "xx", "zzz": "y"})),
            (
                "too long multiline",
                json!({"what": "xx", "note": "12345678901"}),
            ),
            ("too short multiline", json!({"what": "xx", "note": "1"})),
        ] {
            assert!(check(&form, json!({"fields": given})).is_err(), "{why}");
        }
        let given = json!({"fields": {"what": " tea ", "note": "a\r\n\tb"}});
        let expected = json!({"fields": {"what": "tea", "note": "a\r\n\tb"}});
        assert_eq!(check(&form, given), Ok(expected));
        let sparse = check(&form, json!({"fields": {"what": "tea"}})).unwrap();
        assert_eq!(sparse["fields"]["note"], "", "present and empty");
        let as_choice = json!({"fields": {"what": "tea"}, "choices": {"note": ["x"]}});
        assert!(check(&form, as_choice).is_err());
    }

    fn choices() -> Form {
        let options = json!([{"label": "A", "value": "a"}, {"label": "B", "value": "b", "default": true},
            {"label": "C", "value": "c"}]);
        form(json!([
            {"custom_id": "one", "label": "L", "kind": "radio", "options": options},
            {"custom_id": "two", "label": "L", "kind": "select", "options": options,
                "min_values": 2, "max_values": 2, "required": false},
            {"custom_id": "box", "label": "L", "kind": "checkbox", "checked": true},
            {"custom_id": "who", "label": "L", "kind": "people", "required": false, "max_values": 2},
        ]))
    }

    #[test]
    fn choices_are_checked_against_what_was_offered() {
        let form = choices();
        let id = uuid::Uuid::now_v7();
        let of = |given: Value| check(&form, json!({"choices": given}));
        for (why, given) in [
            ("not offered", json!({"one": ["d"]})),
            ("required", json!({"one": []})),
            ("two of one", json!({"one": ["a", "b"]})),
            ("too few", json!({"two": ["a"]})),
            ("too many", json!({"two": ["a", "b", "c"]})),
            ("twice", json!({"two": ["a", "a"]})),
            ("no box", json!({"box": ["false"]})),
            ("no id", json!({"who": ["somebody"]})),
            (
                "the same person",
                json!({"who": [id, id.simple().to_string()]}),
            ),
            ("unknown field", json!({"zzz": []})),
        ] {
            assert!(of(given).is_err(), "{why}");
        }
        let given = json!({"one": ["c"], "two": [], "box": [], "who": [id.simple().to_string()]});
        let given = of(given).unwrap();
        let expected = json!({"one": ["c"], "two": [], "box": [], "who": [id]});
        assert_eq!(given["choices"], expected);
    }

    #[test]
    fn all_answers_together_are_bounded() {
        let many = |fields: usize, rest: Value| {
            let field = |n: usize| {
                let mut field = json!({"custom_id": format!("f{n}"), "label": "L"});
                let rest = rest.as_object().unwrap().clone();
                field.as_object_mut().unwrap().extend(rest);
                field
            };
            form((0..fields).map(field).collect())
        };
        let all = |fields: usize, answer: Value| -> Value {
            (0..fields)
                .map(|n| (format!("f{n}"), answer.clone()))
                .collect()
        };
        let texts = many(11, json!({"max_length": 4000, "required": false}));
        let long = json!("x".repeat(4000));
        assert!(check(&texts, json!({"fields": all(10, long.clone())})).is_ok());
        assert!(check(&texts, json!({"fields": all(11, long)})).is_err());
        let people = json!({"kind": "people", "max_values": 25, "required": false});
        let people = many(11, people);
        let ids: Vec<_> = (0..25).map(|_| uuid::Uuid::now_v7()).collect();
        assert!(check(&people, json!({"choices": all(10, json!(ids))})).is_ok());
        assert!(check(&people, json!({"choices": all(11, json!(ids))})).is_err());
    }

    #[test]
    fn what_nobody_touched_keeps_what_the_bot_chose() {
        let form = form(json!([
            {"custom_id": "one", "label": "L", "kind": "radio",
                "options": [{"label": "A", "value": "a"}, {"label": "B", "value": "b", "default": true}]},
            {"custom_id": "box", "label": "L", "kind": "checkbox", "checked": true},
        ]));
        let expected = json!({"one": ["b"], "box": ["true"]});
        // The second is what an app sends that draws a text field for each.
        for given in [json!({}), json!({"fields": {"one": "", "box": ""}})] {
            assert_eq!(check(&form, given).unwrap()["choices"], expected);
        }
        let typed = json!({"fields": {"one": "b"}});
        assert_eq!(check(&form, typed), Err(UPDATE_THE_APP));
    }
}
