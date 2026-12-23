// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Buttons, menus, text inputs and the layout pieces around them.
//!
//! One flat struct with a numeric `type`, as on the wire: fields of a kind this
//! server does not know stay in `extra` and read back unchanged.

mod answered;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

pub use answered::{Media, answered, readdress};

use crate::embed::null_is_empty;
use crate::emoji::PartialEmoji;

pub const ACTION_ROW: u8 = 1;
pub const BUTTON: u8 = 2;
pub const STRING_SELECT: u8 = 3;
pub const TEXT_INPUT: u8 = 4;
pub const USER_SELECT: u8 = 5;
pub const ROLE_SELECT: u8 = 6;
pub const MENTIONABLE_SELECT: u8 = 7;
pub const CHANNEL_SELECT: u8 = 8;
pub const SECTION: u8 = 9;
pub const TEXT_DISPLAY: u8 = 10;
pub const THUMBNAIL: u8 = 11;
pub const GALLERY: u8 = 12;
pub const FILE: u8 = 13;
pub const SEPARATOR: u8 = 14;
pub const CONTAINER: u8 = 17;
pub const LABEL: u8 = 18;
pub const FILE_UPLOAD: u8 = 19;
pub const RADIO_GROUP: u8 = 21;
pub const CHECKBOX_GROUP: u8 = 22;
pub const CHECKBOX: u8 = 23;
pub const COLOR_PICKER: u8 = 28;

pub const STYLE_PRIMARY: u8 = 1;
pub const STYLE_SECONDARY: u8 = 2;
pub const STYLE_SUCCESS: u8 = 3;
pub const STYLE_DANGER: u8 = 4;
pub const STYLE_LINK: u8 = 5;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Component {
    #[serde(rename = "type")]
    pub kind: u8,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<i64>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub custom_id: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub style: Option<u8>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub label: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        serialize_with = "PartialEmoji::without_nulls"
    )]
    pub emoji: Option<PartialEmoji>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(
        skip_serializing_if = "std::ops::Not::not",
        deserialize_with = "crate::loose::flag"
    )]
    pub disabled: bool,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub placeholder: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub min_values: Option<i64>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub max_values: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub options: Option<Vec<SelectOption>>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub min_length: Option<i64>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_number"
    )]
    pub max_length: Option<i64>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_flag"
    )]
    pub required: Option<bool>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub value: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub content: Option<String>,
    #[serde(
        skip_serializing_if = "Vec::is_empty",
        deserialize_with = "null_is_empty"
    )]
    pub components: Vec<Component>,
    /// A label's single child.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub component: Option<Box<Component>>,
    /// The button or picture beside a section's texts.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub accessory: Option<Box<Component>>,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SelectOption {
    #[serde(deserialize_with = "crate::loose::text")]
    pub label: String,
    #[serde(deserialize_with = "crate::loose::text")]
    pub value: String,
    #[serde(
        skip_serializing_if = "Option::is_none",
        deserialize_with = "crate::loose::maybe_text"
    )]
    pub description: Option<String>,
    #[serde(
        skip_serializing_if = "Option::is_none",
        serialize_with = "PartialEmoji::without_nulls"
    )]
    pub emoji: Option<PartialEmoji>,
    #[serde(
        skip_serializing_if = "std::ops::Not::not",
        deserialize_with = "crate::loose::flag"
    )]
    pub default: bool,
}

impl Component {
    pub fn row(components: Vec<Self>) -> Self {
        Self {
            kind: ACTION_ROW,
            components,
            ..Self::default()
        }
    }

    pub fn is_select(&self) -> bool {
        self.kind == STRING_SELECT || (USER_SELECT..=CHANNEL_SELECT).contains(&self.kind)
    }

    /// This component and everything inside it, outermost first.
    pub fn walk<'a>(&'a self, visit: &mut impl FnMut(&'a Component)) {
        visit(self);
        let single = self.component.iter().chain(&self.accessory);
        for child in self.components.iter().chain(single.map(Box::as_ref)) {
            child.walk(visit);
        }
    }

    fn children_mut(&mut self) -> impl Iterator<Item = &mut Component> {
        let single = self.component.iter_mut().chain(&mut self.accessory);
        self.components.iter_mut().chain(single.map(Box::as_mut))
    }
}

/// Gives every component the number Discord fills in, counted in reading order.
pub fn numbered(mut components: Vec<Component>) -> Vec<Component> {
    fn fill(component: &mut Component, next: &mut i64) {
        if component.id.is_none_or(|id| id == 0) {
            component.id = Some(*next);
        }
        *next += 1;
        for child in component.children_mut() {
            fill(child, next);
        }
    }
    let mut next = 1;
    for component in &mut components {
        fill(component, &mut next);
    }
    components
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn an_unknown_piece_reads_back_unchanged() {
        let sent = json!({"type": 12, "items": [{"media": {"url": "https://example.org/a"}}]});
        let read: Component = serde_json::from_value(sent.clone()).unwrap();
        assert_eq!(serde_json::to_value(read).unwrap(), sent);
    }

    #[test]
    fn numbers_are_filled_in_reading_order() {
        let row = json!({"type": 1, "components": [{"type": 2, "id": 40}, {"type": 2}]});
        let rows = numbered(vec![serde_json::from_value(row).unwrap()]);
        assert_eq!(rows[0].id, Some(1));
        let ids: Vec<_> = rows[0].components.iter().map(|c| c.id).collect();
        assert_eq!(ids, [Some(40), Some(3)]);
    }

    #[test]
    fn a_walk_reaches_a_labels_child() {
        let label = json!({"type": 18, "component": {"type": 4, "custom_id": "why"}});
        let label: Component = serde_json::from_value(label).unwrap();
        let mut found = Vec::new();
        label.walk(&mut |c| found.push(c.kind));
        assert_eq!(found, [LABEL, TEXT_INPUT]);
    }

    #[test]
    fn what_stands_beside_a_section_is_numbered_after_its_texts() {
        let section = json!({"type": 9, "components": [{"type": 10, "content": "a"}],
            "accessory": {"type": 2, "custom_id": "go"}});
        let section = numbered(vec![serde_json::from_value(section).unwrap()]);
        let mut found = Vec::new();
        section[0].walk(&mut |c| found.push((c.kind, c.id)));
        assert_eq!(found, [(9, Some(1)), (10, Some(2)), (2, Some(3))]);
    }
}
