// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A small form a bot opens for the member who pressed its button or chose
//! from its menu. See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use super::select::{self, SelectOption};
use crate::hidden_chars::strip_reading_rewrites;

mod answers;

pub use answers::Answers;

/// Fields a member answers; notes between them count on their own.
pub const MAX_FIELDS: usize = 5;
pub const MAX_NOTES: usize = 5;
pub const MAX_NOTE_CHARS: usize = 4000;
pub const MAX_DESCRIPTION_CHARS: usize = 100;
/// People, roles or channels one field may take.
pub const MAX_PICKED: u8 = 25;
pub const MAX_TITLE_CHARS: usize = 80;
pub const MAX_LABEL_CHARS: usize = 80;
pub const MAX_PLACEHOLDER_CHARS: usize = 100;
/// The longest a field may be allowed to run; a form is for a few words.
pub const MAX_FIELD_CHARS: usize = 1000;
const DEFAULT_FIELD_CHARS: usize = 200;

fn yes() -> bool {
    true
}

fn default_max_length() -> usize {
    DEFAULT_FIELD_CHARS
}

/// What a member does in a field. All but `text` need an app that says it can draw them.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FieldKind {
    #[default]
    Text,
    /// Nothing: `description` is a text to read.
    Note,
    /// A menu of `options`.
    Select,
    /// One of `options`, all of them in sight.
    Radio,
    /// Any of `options`, all of them in sight.
    Checkboxes,
    /// Yes or no.
    Checkbox,
    Person,
    Role,
    PersonOrRole,
    Channel,
}

impl FieldKind {
    #[expect(
        clippy::trivially_copy_pass_by_ref,
        reason = "serde passes a reference"
    )]
    fn is_text(&self) -> bool {
        *self == Self::Text
    }

    pub fn has_options(self) -> bool {
        matches!(self, Self::Select | Self::Radio | Self::Checkboxes)
    }

    /// Whether the answer is the ids of people, roles or channels.
    pub fn is_picked(self) -> bool {
        matches!(
            self,
            Self::Person | Self::Role | Self::PersonOrRole | Self::Channel
        )
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FormField {
    pub custom_id: String,
    #[serde(default, skip_serializing_if = "FieldKind::is_text")]
    pub kind: FieldKind,
    /// Empty on a note only.
    pub label: String,
    /// Smaller text below the label.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub options: Vec<SelectOption>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub min_values: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_values: Option<u8>,
    /// Chosen when the form opens: option values, or ids.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub chosen: Vec<String>,
    /// Which kinds of channel can be picked; empty for all.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub channel_kinds: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub placeholder: Option<String>,
    /// Prefilled text the member may change.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    #[serde(default = "yes")]
    pub required: bool,
    #[serde(default)]
    pub multiline: bool,
    #[serde(default = "default_max_length")]
    pub max_length: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Form {
    /// Names the submission to the bot, like a button's `custom_id`.
    pub custom_id: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub submit_label: Option<String>,
    pub fields: Vec<FormField>,
}

fn visible_text(
    text: &mut String,
    limit: usize,
    hidden: fn(char) -> bool,
    what: &'static str,
) -> Result<(), &'static str> {
    *text = text.trim().to_owned();
    if crate::hidden_chars::draws_nothing(text)
        || text.chars().count() > limit
        || text.chars().any(hidden)
    {
        return Err(what);
    }
    Ok(())
}

/// Checks a form against the caps and trims its text.
pub fn validate(form: &mut Form, hidden: fn(char) -> bool) -> Result<(), &'static str> {
    super::check_custom_id(&form.custom_id, hidden)?;
    visible_text(
        &mut form.title,
        MAX_TITLE_CHARS,
        hidden,
        "a form title must be 1 to 80 visible characters",
    )?;
    if let Some(label) = form.submit_label.as_mut() {
        visible_text(
            label,
            MAX_LABEL_CHARS,
            hidden,
            "a submit label must be 1 to 80 visible characters",
        )?;
    }
    let notes = form.fields.iter().filter(|f| f.kind == FieldKind::Note);
    let notes = notes.count();
    if !(1..=MAX_FIELDS).contains(&(form.fields.len() - notes)) || notes > MAX_NOTES {
        return Err("a form needs 1 to 5 fields");
    }
    let mut seen = HashSet::new();
    for field in &mut form.fields {
        validate_field(field, hidden)?;
        if !seen.insert(field.custom_id.clone()) {
            return Err("field custom_id must be unique within a form");
        }
    }
    Ok(())
}

fn validate_field(field: &mut FormField, hidden: fn(char) -> bool) -> Result<(), &'static str> {
    super::check_custom_id(&field.custom_id, hidden)?;
    if let Some(text) = field.description.as_mut() {
        *text = strip_reading_rewrites(text).trim().to_owned();
        let most = match field.kind {
            FieldKind::Note => MAX_NOTE_CHARS,
            _ => MAX_DESCRIPTION_CHARS,
        };
        if text.chars().count() > most {
            return Err("a field description is too long");
        }
    }
    if field.kind == FieldKind::Note {
        let text = field.description.as_deref().unwrap_or("");
        return match crate::hidden_chars::draws_nothing(text) {
            true => Err("a note needs a description to show"),
            false => Ok(()),
        };
    }
    visible_text(
        &mut field.label,
        MAX_LABEL_CHARS,
        hidden,
        "a field label must be 1 to 80 visible characters",
    )?;
    if field.max_length == 0 || field.max_length > MAX_FIELD_CHARS {
        return Err("a field max_length must be 1 to 1000");
    }
    if let Some(text) = field.placeholder.as_mut() {
        *text = text.trim().to_owned();
        if text.chars().count() > MAX_PLACEHOLDER_CHARS || text.chars().any(hidden) {
            return Err("a field placeholder must be at most 100 visible characters");
        }
    }
    if let Some(text) = &field.value
        && !field.accepts(text, hidden)
    {
        return Err("a field's prefilled value does not fit the field");
    }
    validate_choice(field, hidden)
}

/// The options and bounds of a field that is not typed in.
fn validate_choice(field: &mut FormField, hidden: fn(char) -> bool) -> Result<(), &'static str> {
    let kind = field.kind;
    let known = |one: &String| matches!(one.as_str(), "text" | "voice");
    if !field.channel_kinds.iter().all(known) {
        return Err("a channel kind is text or voice");
    }
    if kind.has_options() {
        select::validate_options(&mut field.options, hidden)?;
    } else if !field.options.is_empty() {
        return Err("only a select, radio or checkboxes field takes options");
    }
    if !kind.has_options() && !kind.is_picked() {
        return match field.chosen.is_empty() && field.max_values.is_none() {
            true => Ok(()),
            false => Err("this kind of field takes no choices"),
        };
    }
    let (min, max) = field.bounds();
    let most = match kind {
        FieldKind::Radio => 1,
        _ if kind.is_picked() => MAX_PICKED,
        _ => u8::try_from(field.options.len()).unwrap_or(u8::MAX),
    };
    if max == 0 || max > most || min > max {
        return Err("min_values and max_values do not fit the field");
    }
    let fits = field.chosen.len() <= usize::from(max) && field.offers(&field.chosen);
    match fits {
        true => Ok(()),
        false => Err("what is chosen at the start does not fit the field"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn invisible(c: char) -> bool {
        c.is_control() || c == '\u{202E}'
    }

    fn form() -> Form {
        Form {
            custom_id: "survey".into(),
            title: "Remind me".into(),
            submit_label: None,
            fields: vec![
                FormField {
                    custom_id: "what".into(),
                    label: "What".into(),
                    required: true,
                    multiline: false,
                    max_length: 10,
                    ..FormField::default()
                },
                FormField {
                    custom_id: "note".into(),
                    label: "Note".into(),
                    required: false,
                    multiline: true,
                    max_length: 10,
                    ..FormField::default()
                },
            ],
        }
    }

    fn answers(pairs: &[(&str, &str)]) -> Answers {
        let pairs = pairs.iter();
        Answers {
            fields: pairs.map(|(k, v)| ((*k).into(), (*v).into())).collect(),
            ..Answers::default()
        }
    }

    fn choice(id: &str, values: &[&str]) -> Answers {
        let values = values.iter().map(|v| (*v).to_owned()).collect();
        Answers {
            choices: [(id.to_owned(), values)].into(),
            ..Answers::default()
        }
    }

    fn one_field(field: FormField) -> Result<Form, &'static str> {
        let mut form = Form {
            fields: vec![FormField {
                custom_id: "f".into(),
                label: "F".into(),
                max_length: 10,
                ..field
            }],
            ..form()
        };
        validate(&mut form, invisible).map(|()| form)
    }

    fn menu(kind: FieldKind, count: usize) -> FormField {
        let option = |n: usize| SelectOption {
            label: n.to_string(),
            value: n.to_string(),
            description: None,
        };
        FormField {
            kind,
            options: (0..count).map(option).collect(),
            required: true,
            ..FormField::default()
        }
    }

    #[test]
    fn a_choice_must_be_offered_and_of_the_asked_number() {
        let form = one_field(FormField {
            min_values: Some(2),
            max_values: Some(3),
            ..menu(FieldKind::Select, 4)
        })
        .unwrap();
        assert!(form.needs_rich_app());
        for wrong in [
            &[][..],
            &["0"],
            &["0", "9"],
            &["0", "0"],
            &["0", "1", "2", "3"],
        ] {
            let given = form.check_answers(choice("f", wrong), invisible);
            assert!(given.is_err(), "{wrong:?}");
        }
        let given = choice("f", &["0", "2"]);
        assert_eq!(form.check_answers(given.clone(), invisible), Ok(given));
        let typed = form.check_answers(answers(&[("f", "0")]), invisible);
        assert!(typed.is_err());
    }

    #[test]
    fn a_field_only_takes_what_belongs_to_its_kind() {
        let two = FormField {
            max_values: Some(2),
            ..menu(FieldKind::Radio, 3)
        };
        assert!(one_field(two).is_err());
        assert!(one_field(menu(FieldKind::Select, 0)).is_err());
        assert!(one_field(menu(FieldKind::Text, 2)).is_err());
        assert!(one_field(menu(FieldKind::Person, 2)).is_err());
        assert!(one_field(menu(FieldKind::Person, 0)).is_ok());
        let odd = FormField {
            chosen: vec!["9".into()],
            ..menu(FieldKind::Select, 2)
        };
        assert!(one_field(odd).is_err());
        assert!(one_field(menu(FieldKind::Note, 0)).is_err(), "only a note");
    }

    #[test]
    fn a_checkbox_answers_yes_or_no_and_an_old_form_reads_as_text() {
        let form = one_field(FormField {
            kind: FieldKind::Checkbox,
            ..FormField::default()
        })
        .unwrap();
        let blank = form.check_answers(Answers::default(), invisible).unwrap();
        assert_eq!(blank.fields["f"], "false");
        let old = serde_json::json!({"custom_id": "a", "label": "A"});
        let old: FormField = serde_json::from_value(old).unwrap();
        assert_eq!((old.kind, old.required), (FieldKind::Text, true));
        assert!(serde_json::to_value(old).unwrap().get("kind").is_none());
    }

    #[test]
    fn answers_are_checked_against_each_field() {
        let form = form();
        for (why, given) in [
            ("blank required", answers(&[("what", "  ")])),
            ("missing required", answers(&[("note", "n")])),
            ("too long", answers(&[("what", "12345678901")])),
            ("invisible", answers(&[("what", "a\u{202E}b")])),
            ("newline in a single line", answers(&[("what", "a\nb")])),
            ("unknown field", answers(&[("what", "x"), ("zzz", "y")])),
            (
                "too long multiline",
                answers(&[("what", "x"), ("note", "12345678901")]),
            ),
        ] {
            assert!(form.check_answers(given, invisible).is_err(), "{why}");
        }
        let ok = form
            .check_answers(answers(&[("what", " tea "), ("note", "a\nb")]), invisible)
            .unwrap();
        assert_eq!(ok, answers(&[("what", "tea"), ("note", "a\nb")]));
        let sparse = form
            .check_answers(answers(&[("what", "tea")]), invisible)
            .unwrap();
        assert_eq!(
            sparse.fields["note"], "",
            "an unanswered optional field is present and empty"
        );
    }

    #[test]
    fn a_multiline_answer_keeps_pasted_tabs_and_crlf() {
        let form = form();
        let ok = form
            .check_answers(answers(&[("what", "x"), ("note", "a\r\n\tb")]), invisible)
            .unwrap();
        assert_eq!(ok.fields["note"], "a\r\n\tb");
        let tab = form.check_answers(answers(&[("what", "a\tb")]), invisible);
        assert_eq!(tab, Err("a field's answer holds invisible characters"));
    }

    #[test]
    fn a_form_is_bounded() {
        let mut f = form();
        assert!(validate(&mut f, invisible).is_ok());
        f.fields.clear();
        assert!(validate(&mut f, invisible).is_err());
        let mut f = form();
        f.fields[1].custom_id = "what".into();
        assert!(validate(&mut f, invisible).is_err(), "duplicate field id");
        let mut f = form();
        f.fields[0].max_length = MAX_FIELD_CHARS + 1;
        assert!(validate(&mut f, invisible).is_err());
        let mut f = form();
        f.fields[0].value = Some("x".repeat(11));
        assert!(
            validate(&mut f, invisible).is_err(),
            "prefill past max_length"
        );
        let mut f = form();
        f.title = "t\u{202E}".into();
        assert!(validate(&mut f, invisible).is_err());
        let mut f = form();
        f.fields = (0..=MAX_FIELDS)
            .map(|n| FormField {
                custom_id: format!("f{n}"),
                ..form().fields[0].clone()
            })
            .collect();
        assert!(validate(&mut f, invisible).is_err(), "six fields");
    }
}
