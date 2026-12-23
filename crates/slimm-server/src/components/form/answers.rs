// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a member entered into a form, checked against its fields.

use std::collections::{BTreeMap, HashSet};

use serde::Serialize;

use super::{FieldKind, Form, FormField};

impl FormField {
    /// How few and how many choices the field takes once it is answered.
    pub fn bounds(&self) -> (u8, u8) {
        (self.min_values.unwrap_or(1), self.max_values.unwrap_or(1))
    }

    /// Whether each value is one of the options, none twice. Ids are looked up elsewhere.
    pub(super) fn offers(&self, values: &[String]) -> bool {
        let mut seen = HashSet::new();
        let known = |value: &String| {
            !self.kind.has_options() || self.options.iter().any(|one| one.value == *value)
        };
        values
            .iter()
            .all(|value| known(value) && seen.insert(value))
    }

    fn check_choice(&self, values: &[String]) -> Result<(), &'static str> {
        let (min, max) = self.bounds();
        if values.is_empty() && !self.required {
            return Ok(());
        }
        if values.is_empty() {
            return Err("a required field was left empty");
        }
        let count = values.len();
        if count < usize::from(min) || count > usize::from(max) {
            return Err("a field has too few or too many choices");
        }
        match self.offers(values) {
            true => Ok(()),
            false => Err("a choice is not one this field offers"),
        }
    }

    pub(super) fn accepts(&self, text: &str, hidden: fn(char) -> bool) -> bool {
        text.chars().count() <= self.max_length && !self.holds_hidden(text, hidden)
    }

    fn checked_text(&self, text: &str, hidden: fn(char) -> bool) -> Result<String, &'static str> {
        let text = if self.multiline {
            text.trim_end()
        } else {
            text.trim()
        };
        if self.required && text.trim().is_empty() {
            return Err("a required field was left empty");
        }
        if text.chars().count() > self.max_length {
            return Err("a field's answer is too long");
        }
        if self.holds_hidden(text, hidden) {
            return Err("a field's answer holds invisible characters");
        }
        Ok(text.to_owned())
    }

    /// A multiline field keeps line breaks and tabs, which pasted text carries.
    fn holds_hidden(&self, text: &str, hidden: fn(char) -> bool) -> bool {
        let layout = |c: char| self.multiline && matches!(c, '\n' | '\r' | '\t');
        text.chars().any(|c| !layout(c) && hidden(c))
    }
}

/// What a member entered, by field `custom_id`.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Answers {
    /// Typed texts, and `true` or `false` for a checkbox.
    pub fields: BTreeMap<String, String>,
    /// Chosen option values or ids.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub choices: BTreeMap<String, Vec<String>>,
}

impl Form {
    /// Whether an app that draws only text fields would show it wrongly.
    pub fn needs_rich_app(&self) -> bool {
        self.fields.iter().any(|field| !field.kind.is_text())
    }

    /// The member's answers as the bot receives them: every field present,
    /// an unanswered optional one empty. `Err` is the wire-facing text.
    pub fn check_answers(
        &self,
        mut given: Answers,
        hidden: fn(char) -> bool,
    ) -> Result<Answers, &'static str> {
        let mut answers = Answers::default();
        for field in &self.fields {
            let id = &field.custom_id;
            match field.kind {
                FieldKind::Note => {}
                FieldKind::Text => {
                    let text = given.fields.remove(id).unwrap_or_default();
                    answers
                        .fields
                        .insert(id.clone(), field.checked_text(&text, hidden)?);
                }
                FieldKind::Checkbox => {
                    let ticked = given.fields.remove(id).is_some_and(|text| text == "true");
                    if field.required && !ticked {
                        return Err("a required field was left empty");
                    }
                    answers.fields.insert(id.clone(), ticked.to_string());
                }
                _ => {
                    let values = given.choices.remove(id).unwrap_or_default();
                    field.check_choice(&values)?;
                    answers.choices.insert(id.clone(), values);
                }
            }
        }
        if !given.fields.is_empty() || !given.choices.is_empty() {
            return Err("an answer names a field the form does not have");
        }
        Ok(answers)
    }
}
