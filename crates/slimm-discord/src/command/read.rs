// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reading a command as it was sent, with a `type` that is none named by its place.
//!
//! Discord takes text for the type of a command and refuses it for the type of an option.

use serde_json::Value;

use super::validate::join;
use super::{CHAT, CommandBody, MESSAGE};
use crate::error::FieldErrors;
use crate::loose::whole;

/// How many wrong options of one list are named.
const NAMED: usize = 25;

/// The command in `sent`, or `None` with what is wrong added below `at`.
pub fn read(sent: Value, at: &str, errors: &mut FieldErrors) -> Option<CommandBody> {
    if sent.is_null() {
        return Some(CommandBody::default());
    }
    let mut wrong = false;
    let kind = sent.get("type").filter(|kind| !kind.is_null());
    match kind.map(whole) {
        Some(None) => {
            wrong = true;
            errors.add(&join(at, "type"), "NUMBER_TYPE_COERCE", "Value is not int.");
        }
        Some(Some(kind)) if !(i64::from(CHAT)..=i64::from(MESSAGE)).contains(&kind) => {
            wrong = true;
            let said = "Value must be one of {1, 2, 3}.";
            errors.add(&join(at, "type"), "BASE_TYPE_CHOICES", said);
        }
        _ => {}
    }
    wrong |= wrong_options(&sent, at, errors);
    if wrong {
        return None;
    }
    match serde_json::from_value(sent) {
        Ok(body) => Some(body),
        Err(wrong) => {
            errors.unreadable_at(at, &wrong);
            None
        }
    }
}

/// Whether an option below `one` has a type that is no number.
fn wrong_options(one: &Value, at: &str, errors: &mut FieldErrors) -> bool {
    let Some(Value::Array(options)) = one.get("options") else {
        return false;
    };
    let at = join(at, "options");
    let mut wrong = 0;
    for (index, option) in options.iter().enumerate() {
        let here = join(&at, &index.to_string());
        let is_number = |kind: &Value| kind.as_u64().is_some_and(|kind| u8::try_from(kind).is_ok());
        if option.get("type").is_some_and(|kind| !is_number(kind)) {
            let said = "Value must be one of {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}.";
            errors.add(&join(&here, "type"), "UNION_TYPE_CHOICES", said);
            wrong += 1;
        } else if wrong_options(option, &here, errors) {
            wrong += 1;
        }
        if wrong == NAMED {
            break;
        }
    }
    wrong > 0
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn said(sent: Value, at: &str) -> Result<CommandBody, String> {
        let mut errors = FieldErrors::default();
        read(sent, at, &mut errors).ok_or_else(|| {
            let body = errors.done().unwrap_err().into_body();
            body.errors.unwrap().to_string()
        })
    }

    #[test]
    fn the_type_of_a_command_is_loose_and_that_of_an_option_is_not() {
        for kind in [json!("1"), json!(1.0), json!(1)] {
            let body = said(json!({"name": "a", "type": kind}), "").unwrap();
            assert_eq!(body.kind, Some(1));
        }
        assert_eq!(said(json!({"type": null}), "").unwrap().kind, None);
        let one = said(json!({"type": "one"}), "").unwrap_err();
        assert!(one.starts_with(r#"{"type":"#) && one.contains("NUMBER_TYPE_COERCE"));
        assert!(
            said(json!({"type": 300}), "")
                .unwrap_err()
                .contains("BASE_TYPE_CHOICES")
        );

        let inner = json!([{"type": 3}, {"type": "3"}]);
        let nested = json!({"options": [{"type": 1, "options": inner}]});
        let deep = said(nested, "4").unwrap_err();
        let place = r#"{"4":{"options":{"0":{"options":{"1":{"type":"#;
        assert!(
            deep.starts_with(place) && deep.contains("UNION_TYPE_CHOICES"),
            "{deep}"
        );
    }
}
