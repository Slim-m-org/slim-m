// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One field of a form: a text to type, or something to choose.

use serde::{Deserialize, Serialize};

use super::{MAX_LABEL_CHARS, MAX_SMALL_TEXT_CHARS, visible_text};

/// The longest a text field may be allowed to run.
pub const MAX_FIELD_CHARS: usize = 4000;
const DEFAULT_FIELD_CHARS: usize = 200;
const MAX_OPTIONS: usize = 25;
/// Of the kinds that are drawn as a list and not as a menu.
const MAX_LISTED: usize = 10;
/// People, roles or channels in one field, and in one menu of a message.
pub const MAX_CHOSEN: u8 = 25;
pub const MAX_FILES: u8 = 10;
const MAX_FILE_TYPES: usize = 10;
const MAX_FILE_TYPE_CHARS: usize = 16;

/// Shown in the text field an app draws for a kind it does not know.
const NOT_IN_THIS_APP: &str = "Update the app to answer this";

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FieldKind {
    #[default]
    Text,
    /// A menu of the bot's own options.
    Select,
    /// One of a few options, all in sight.
    Radio,
    /// Any of a few options, all in sight.
    Checkboxes,
    /// Yes or no.
    Checkbox,
    People,
    Roles,
    PeopleAndRoles,
    Channels,
    Files,
}

impl FieldKind {
    pub fn is_text(&self) -> bool {
        *self == Self::Text
    }

    fn has_options(self) -> bool {
        matches!(self, Self::Select | Self::Radio | Self::Checkboxes)
    }

    /// Whether what is chosen are people, roles or channels, by their ids.
    pub fn is_of_ids(self) -> bool {
        matches!(
            self,
            Self::People | Self::Roles | Self::PeopleAndRoles | Self::Channels
        )
    }

    /// Whether each choice costs the server a look at the database.
    pub(super) fn is_looked_up(self) -> bool {
        self.is_of_ids() || self == Self::Files
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ChannelKind {
    Text,
    Voice,
    Canvas,
    Category,
    Thread,
    PrivateThread,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FormOption {
    pub label: String,
    /// What the bot receives when this option is chosen.
    pub value: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// Whether it is chosen from the start.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub default: bool,
}

/// What a field does not name has the same meaning as in [`FormField::default`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct FormField {
    pub custom_id: String,
    pub label: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub placeholder: Option<String>,
    /// Prefilled text the member may change.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub value: Option<String>,
    pub required: bool,
    pub multiline: bool,
    pub max_length: usize,
    #[serde(skip_serializing_if = "is_zero")]
    pub min_length: usize,
    #[serde(skip_serializing_if = "FieldKind::is_text")]
    pub kind: FieldKind,
    /// Small text below the label.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    /// The placeholder of a field that is not a text. The server moves it here, because an app
    /// that knows only texts shows `placeholder`, and there it has to say that it is too old.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub prompt: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub options: Vec<FormOption>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub min_values: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_values: Option<u8>,
    /// Whether a checkbox is ticked from the start.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub checked: bool,
    /// The people, roles or channels chosen from the start.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub default_values: Vec<String>,
    /// Which channels there are to choose from; none named is every kind.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub channel_kinds: Vec<ChannelKind>,
    /// Endings such as `.png`, or kinds such as `image/*`; none named is every file.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub file_types: Vec<String>,
}

#[expect(
    clippy::trivially_copy_pass_by_ref,
    reason = "serde passes a reference"
)]
fn is_zero(count: &usize) -> bool {
    *count == 0
}

impl Default for FormField {
    fn default() -> Self {
        Self {
            custom_id: String::new(),
            label: String::new(),
            placeholder: None,
            value: None,
            required: true,
            multiline: false,
            max_length: DEFAULT_FIELD_CHARS,
            min_length: 0,
            kind: FieldKind::Text,
            description: None,
            prompt: None,
            options: Vec::new(),
            min_values: None,
            max_values: None,
            checked: false,
            default_values: Vec::new(),
            channel_kinds: Vec::new(),
            file_types: Vec::new(),
        }
    }
}

type Checked = Result<(), &'static str>;

/// Trims an optional text, and takes one with nothing in it for none.
fn small_text(text: &mut Option<String>, hidden: fn(char) -> bool, what: &'static str) -> Checked {
    let trimmed = text.take().map(|text| text.trim().to_owned());
    *text = trimmed.filter(|text| !text.is_empty());
    let is_wrong =
        |text: &String| text.chars().count() > MAX_SMALL_TEXT_CHARS || text.chars().any(hidden);
    match text.as_ref().is_some_and(is_wrong) {
        true => Err(what),
        false => Ok(()),
    }
}

impl FormField {
    pub(super) fn validate(&mut self, hidden: fn(char) -> bool) -> Checked {
        super::super::check_custom_id(&self.custom_id, hidden)?;
        visible_text(
            &mut self.label,
            MAX_LABEL_CHARS,
            hidden,
            "a field label must be 1 to 80 visible characters",
        )?;
        let said = "a field description must be at most 100 visible characters";
        small_text(&mut self.description, hidden, said)?;
        let said = "a field placeholder must be at most 100 visible characters";
        small_text(&mut self.placeholder, hidden, said)?;
        match self.kind {
            FieldKind::Text => self.validate_text(hidden),
            _ => self.validate_choice(hidden),
        }
    }

    fn validate_text(&mut self, hidden: fn(char) -> bool) -> Checked {
        if self.max_length == 0 || self.max_length > MAX_FIELD_CHARS {
            return Err("a field max_length must be 1 to 4000");
        }
        if self.min_length > self.max_length {
            return Err("a field min_length cannot exceed its max_length");
        }
        let does_not_fit = |text: &String| {
            text.chars().count() > self.max_length || self.holds_hidden(text, hidden)
        };
        if self.value.as_ref().is_some_and(does_not_fit) {
            return Err("a field's prefilled value does not fit the field");
        }
        *self = Self {
            custom_id: std::mem::take(&mut self.custom_id),
            label: std::mem::take(&mut self.label),
            placeholder: self.placeholder.take(),
            value: self.value.take(),
            required: self.required,
            multiline: self.multiline,
            max_length: self.max_length,
            min_length: self.min_length,
            description: self.description.take(),
            ..Self::default()
        };
        Ok(())
    }

    /// Leaves nothing on the field that its kind has no use for, and the numbers that hold.
    fn validate_choice(&mut self, hidden: fn(char) -> bool) -> Checked {
        let kind = self.kind;
        if kind.has_options() {
            self.validate_options(hidden)?;
        }
        let most = match kind {
            FieldKind::Select | FieldKind::Checkboxes => self.options.len() as u8,
            FieldKind::Radio | FieldKind::Checkbox => 1,
            FieldKind::Files => MAX_FILES,
            _ => MAX_CHOSEN,
        };
        let usual = if kind == FieldKind::Checkboxes {
            most
        } else {
            1
        };
        let max_values = self.max_values.unwrap_or(usual);
        if max_values == 0 || max_values > most {
            return Err("max_values must be at least 1 and no more than the field can take");
        }
        let min_values = self.min_values.unwrap_or(1);
        if min_values > max_values {
            return Err("min_values cannot exceed max_values");
        }
        let chosen = match kind.is_of_ids() {
            true => self.default_values.len(),
            false => self.options.iter().filter(|option| option.default).count(),
        };
        if chosen > usize::from(max_values) {
            return Err("a field cannot start with more choices than max_values");
        }
        self.validate_file_types()?;
        *self = Self {
            custom_id: std::mem::take(&mut self.custom_id),
            label: std::mem::take(&mut self.label),
            description: self.description.take(),
            prompt: self.placeholder.take(),
            placeholder: Some(NOT_IN_THIS_APP.to_owned()),
            kind,
            // A box that is not ticked is an answer.
            required: self.required && min_values > 0 && kind != FieldKind::Checkbox,
            min_values: Some(min_values),
            max_values: Some(max_values),
            ..self.for_kind()
        };
        Ok(())
    }

    /// A field with only what is chosen from.
    fn for_kind(&mut self) -> Self {
        let mut bare = Self::default();
        match self.kind {
            FieldKind::Text => {}
            FieldKind::Select | FieldKind::Radio | FieldKind::Checkboxes => {
                bare.options = std::mem::take(&mut self.options);
            }
            FieldKind::Checkbox => bare.checked = self.checked,
            FieldKind::Files => bare.file_types = std::mem::take(&mut self.file_types),
            FieldKind::People | FieldKind::Roles | FieldKind::PeopleAndRoles => {
                bare.default_values = std::mem::take(&mut self.default_values);
            }
            FieldKind::Channels => {
                bare.default_values = std::mem::take(&mut self.default_values);
                bare.channel_kinds = std::mem::take(&mut self.channel_kinds);
            }
        }
        bare
    }

    fn validate_options(&mut self, hidden: fn(char) -> bool) -> Checked {
        let allowed = match self.kind {
            FieldKind::Select => 1..=MAX_OPTIONS,
            FieldKind::Radio => 2..=MAX_LISTED,
            _ => 1..=MAX_LISTED,
        };
        if !allowed.contains(&self.options.len()) {
            return Err("a select needs 1 to 25 options, radio 2 to 10 and checkboxes 1 to 10");
        }
        let mut values = std::collections::HashSet::new();
        for option in &mut self.options {
            visible_text(
                &mut option.label,
                MAX_SMALL_TEXT_CHARS,
                hidden,
                "an option label must be 1 to 100 visible characters",
            )?;
            super::super::check_custom_id(&option.value, hidden)
                .map_err(|_| "an option value must be 1 to 100 visible characters")?;
            let said = "an option description must be at most 100 visible characters";
            small_text(&mut option.description, hidden, said)?;
            if !values.insert(option.value.as_str()) {
                return Err("option values must be unique within a field");
            }
        }
        Ok(())
    }

    fn validate_file_types(&mut self) -> Checked {
        let is_right = |one: &String| {
            (1..=MAX_FILE_TYPE_CHARS).contains(&one.len())
                && one.bytes().all(|byte| byte.is_ascii_graphic())
        };
        match self.file_types.len() <= MAX_FILE_TYPES && self.file_types.iter().all(is_right) {
            true => Ok(()),
            false => Err("file_types takes at most 10 endings or kinds of 1 to 16 characters"),
        }
    }

    /// A multiline field keeps line breaks and tabs, which pasted text carries.
    pub(super) fn holds_hidden(&self, text: &str, hidden: fn(char) -> bool) -> bool {
        let layout = |c: char| self.multiline && matches!(c, '\n' | '\r' | '\t');
        text.chars().any(|c| !layout(c) && hidden(c))
    }

    /// What is chosen when the person touches nothing.
    pub(super) fn chosen_at_first(&self) -> Vec<String> {
        match self.kind {
            FieldKind::Checkbox if self.checked => vec![super::answers::TICKED.to_owned()],
            _ if self.kind.is_of_ids() => self.default_values.clone(),
            _ => {
                let chosen = self.options.iter().filter(|option| option.default);
                chosen.map(|option| option.value.clone()).collect()
            }
        }
    }

    /// Whether the field takes a file with this name and this kind of content.
    pub fn takes_file(&self, name: &str, content_type: &str) -> bool {
        let name = name.to_lowercase();
        let takes = |wanted: &String| {
            let wanted = wanted.to_lowercase();
            match wanted.split_once('/') {
                Some((kind, "*")) => content_type.split('/').next() == Some(kind),
                Some(_) => content_type == wanted,
                None => name.ends_with(&format!(".{}", wanted.trim_start_matches(['*', '.']))),
            }
        };
        self.file_types.is_empty() || self.file_types.iter().any(takes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(field: serde_json::Value) -> Result<FormField, &'static str> {
        let mut field: FormField = serde_json::from_value(field).unwrap();
        (field.custom_id, field.label) = ("f".into(), "F".into());
        field.validate(char::is_control)?;
        Ok(field)
    }

    fn options(count: usize, default: bool) -> serde_json::Value {
        let one =
            |n| serde_json::json!({"label": "o", "value": format!("v{n}"), "default": default});
        (0..count).map(one).collect()
    }

    #[test]
    fn a_text_field_is_written_as_it_always_was() {
        let field = read(serde_json::json!({"placeholder": " "})).unwrap();
        let written = serde_json::json!({"custom_id": "f", "label": "F", "required": true,
            "multiline": false, "max_length": 200});
        assert_eq!(serde_json::to_value(field).unwrap(), written);
    }

    #[test]
    fn an_app_that_knows_only_texts_is_told_to_update() {
        let field = serde_json::json!({"kind": "select", "placeholder": "Pick", "value": "x",
            "options": options(3, false), "channel_kinds": ["text"], "default_values": ["1"]});
        let field = read(field).unwrap();
        assert_eq!(field.placeholder.as_deref(), Some(NOT_IN_THIS_APP));
        assert_eq!(field.prompt.as_deref(), Some("Pick"));
        assert_eq!((field.min_values, field.max_values), (Some(1), Some(1)));
        assert!(field.value.is_none() && field.default_values.is_empty());
        assert!(field.channel_kinds.is_empty());
    }

    #[test]
    fn what_may_stay_empty_is_not_required() {
        let of = |more: serde_json::Value| read(more).unwrap().required;
        assert!(of(serde_json::json!({"kind": "people"})));
        assert!(!of(serde_json::json!({"kind": "people", "min_values": 0})));
        assert!(!of(serde_json::json!({"kind": "checkbox"})));
        assert!(!of(serde_json::json!({"kind": "files", "required": false})));
    }

    #[test]
    fn a_choice_is_bounded() {
        for (why, field) in [
            ("no options", serde_json::json!({"kind": "select"})),
            (
                "26 options",
                serde_json::json!({"kind": "select", "options": options(26, false)}),
            ),
            (
                "one radio button",
                serde_json::json!({"kind": "radio", "options": options(1, false)}),
            ),
            (
                "11 boxes",
                serde_json::json!({"kind": "checkboxes", "options": options(11, false)}),
            ),
            (
                "two chosen",
                serde_json::json!({"kind": "radio", "options": options(2, true)}),
            ),
            (
                "two of one",
                serde_json::json!({"kind": "radio", "options": options(2, false), "max_values": 2}),
            ),
            (
                "none at most",
                serde_json::json!({"kind": "people", "max_values": 0}),
            ),
            (
                "26 people",
                serde_json::json!({"kind": "people", "max_values": 26}),
            ),
            (
                "11 files",
                serde_json::json!({"kind": "files", "max_values": 11}),
            ),
            (
                "more than most",
                serde_json::json!({"kind": "roles", "min_values": 3, "max_values": 2}),
            ),
            (
                "two channels",
                serde_json::json!({"kind": "channels", "default_values": ["a", "b"]}),
            ),
            (
                "a long type",
                serde_json::json!({"kind": "files", "file_types": ["x".repeat(17)]}),
            ),
            (
                "twice",
                serde_json::json!({"kind": "select", "options": [
                {"label": "a", "value": "v"}, {"label": "b", "value": "v"}]}),
            ),
        ] {
            assert!(read(field).is_err(), "{why}");
        }
    }

    #[test]
    fn a_file_is_taken_by_its_ending_or_its_kind() {
        let field = |types: &[&str]| FormField {
            file_types: types.iter().map(|&one| one.to_owned()).collect(),
            ..FormField::default()
        };
        assert!(field(&[]).takes_file("a", "text/plain"));
        for wanted in [".png", "png", "PNG", "*.png", "image/*", "image/png"] {
            assert!(
                field(&[wanted]).takes_file("A.PNG", "image/png"),
                "{wanted}"
            );
            assert!(
                !field(&[wanted]).takes_file("apng", "text/plain"),
                "{wanted}"
            );
        }
    }
}
