// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A form a bot opens for the member who pressed its button, chose from its menu or ran its
//! command. See docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.

mod answers;
mod field;

use serde::{Deserialize, Serialize};

use crate::arrange::Arrange as _;

pub use answers::{Answers, UPDATE_THE_APP};
pub use field::{
    ChannelKind, FieldKind, FormField, FormOption, MAX_CHOSEN, MAX_FIELD_CHARS, MAX_FILES,
};

/// Fields and texts together.
pub const MAX_PIECES: usize = 40;
pub const MAX_TITLE_CHARS: usize = 80;
pub const MAX_LABEL_CHARS: usize = 80;
pub const MAX_SMALL_TEXT_CHARS: usize = 100;
pub const MAX_TEXT_CHARS: usize = 4000;
/// Typed in all fields of a form together.
pub const MAX_TYPED_CHARS: usize = 40_000;
/// People, roles, channels and files chosen in a form together, as each is looked up.
pub const MAX_CHOSEN_IDS: usize = 250;

/// Text between the fields, which nobody answers.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FormText {
    /// How many fields stand before it.
    pub at: usize,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Form {
    /// Names the submission to the bot, like a button's `custom_id`.
    pub custom_id: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub submit_label: Option<String>,
    pub fields: Vec<FormField>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub texts: Vec<FormText>,
}

impl Form {
    /// Holds what is filled in from the start to the bounds of an answer, as it is sent like that
    /// where nobody touches it.
    pub(crate) fn fits_together(&self) -> Result<(), &'static str> {
        let filled_in = self.fields.iter().filter_map(|field| field.value.as_ref());
        if filled_in.map(|text| text.chars().count()).sum::<usize>() > MAX_TYPED_CHARS {
            return Err("a form's prefilled values must be at most 40000 characters together");
        }
        let chosen = self.fields.iter().map(|field| field.default_values.len());
        if chosen.sum::<usize>() > MAX_CHOSEN_IDS {
            return Err("a form's default_values must be at most 250 together");
        }
        Ok(())
    }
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

/// Checks a form against the caps, trims its text, and says for each field what it takes.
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
    if form.fields.is_empty() || form.fields.len() + form.texts.len() > MAX_PIECES {
        return Err("a form needs a field, and at most 40 fields and texts");
    }
    for one in &mut form.texts {
        one.text = one.text.trim().to_owned();
        let layout = |c: char| matches!(c, '\n' | '\r' | '\t');
        let is_hidden = one.text.chars().any(|c| !layout(c) && hidden(c));
        let is_blank = crate::hidden_chars::draws_nothing(&one.text);
        if is_blank || is_hidden || one.text.chars().count() > MAX_TEXT_CHARS {
            return Err("a form text must be 1 to 4000 visible characters");
        }
        if one.at > form.fields.len() {
            return Err("a form text must name how many of the fields stand before it");
        }
    }
    form.texts.arrange_by_key(|one| one.at);
    let mut seen = std::collections::HashSet::new();
    for field in &mut form.fields {
        field.validate(hidden)?;
        if !seen.insert(field.custom_id.clone()) {
            return Err("field custom_id must be unique within a form");
        }
    }
    form.fits_together()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn invisible(c: char) -> bool {
        c.is_control() || c == '\u{202E}'
    }

    fn text(id: &str) -> FormField {
        FormField {
            custom_id: id.into(),
            label: "What".into(),
            max_length: 10,
            ..FormField::default()
        }
    }

    fn form() -> Form {
        Form {
            custom_id: "survey".into(),
            title: "Remind me".into(),
            submit_label: None,
            fields: vec![text("what"), text("note")],
            texts: Vec::new(),
        }
    }

    #[test]
    fn a_form_is_bounded() {
        let mut f = form();
        assert!(validate(&mut f, invisible).is_ok());
        let refused = |change: fn(&mut Form)| {
            let mut form = form();
            change(&mut form);
            validate(&mut form, invisible).is_err()
        };
        assert!(refused(|f| f.fields.clear()), "no fields");
        assert!(refused(|f| f.fields[1].custom_id = "what".into()));
        assert!(refused(|f| f.fields[0].max_length = MAX_FIELD_CHARS + 1));
        assert!(refused(|f| f.fields[0].min_length = 11), "over max_length");
        assert!(refused(|f| f.fields[0].value = Some("x".repeat(11))));
        let full = |fields: usize| {
            let mut form = form();
            form.fields = (0..fields).map(|n| text(&format!("f{n}"))).collect();
            for field in &mut form.fields {
                field.max_length = MAX_FIELD_CHARS;
                field.value = Some("x".repeat(MAX_FIELD_CHARS));
            }
            validate(&mut form, invisible)
        };
        assert_eq!((full(10).is_ok(), full(11).is_ok()), (true, false));
        assert!(refused(|f| f.title = "t\u{202E}".into()));
        assert!(refused(|f| {
            f.fields = (0..=MAX_PIECES).map(|n| text(&format!("f{n}"))).collect();
        }));
    }

    #[test]
    fn texts_stand_between_the_fields_and_count_with_them() {
        let with = |at: usize, text: &str| {
            let mut form = form();
            let text = text.to_owned();
            form.texts = vec![
                FormText { at, text },
                FormText {
                    at: 0,
                    text: "first".into(),
                },
            ];
            validate(&mut form, invisible).map(|()| form.texts)
        };
        let texts = with(2, " a\n- b ").unwrap();
        assert_eq!((texts[0].at, texts[1].text.as_str()), (0, "a\n- b"));
        for (at, text) in [(3, "a"), (0, " "), (0, "a\u{202E}")] {
            assert!(with(at, text).is_err(), "{at} {text:?}");
        }
        assert!(with(0, &"x".repeat(MAX_TEXT_CHARS + 1)).is_err());
        let mut many = form();
        many.texts = vec![
            FormText {
                at: 0,
                text: "x".into()
            };
            MAX_PIECES - 1
        ];
        assert!(validate(&mut many, invisible).is_err());
    }
}
