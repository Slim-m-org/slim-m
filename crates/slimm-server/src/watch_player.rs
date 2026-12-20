// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a bot states about the player of its watch session: the control that
//! seeks, the registered controls a seek bar replaces, and the choices that
//! only this title has. See docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.

use serde::{Deserialize, Serialize};

use crate::bot_ui::{UiOption, check_id, checked_label_up_to};

pub const MAX_HIDDEN_CONTROLS: usize = 8;
pub const MAX_CHOICES: usize = 8;
pub const MAX_CHOICE_OPTIONS: usize = 64;
pub const MAX_CHOICE_LABEL_CHARS: usize = 64;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct WatchPlayer {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seek_control_id: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub hidden_control_ids: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub choices: Vec<WatchPlayerChoice>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WatchPlayerChoice {
    pub control_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub selected_id: Option<String>,
    pub options: Vec<UiOption>,
}

impl WatchPlayer {
    /// Checks the caps and text rules and returns the player with labels trimmed.
    /// The error is the wire-facing text.
    pub fn validate(mut self, hidden: fn(char) -> bool) -> Result<Self, &'static str> {
        if let Some(id) = &self.seek_control_id {
            check_id(id)?;
        }
        if self.hidden_control_ids.len() > MAX_HIDDEN_CONTROLS {
            return Err("player hides too many controls");
        }
        for id in &self.hidden_control_ids {
            check_id(id)?;
        }
        if self.choices.len() > MAX_CHOICES {
            return Err("player offers too many choices");
        }
        let mut seen = std::collections::HashSet::new();
        for choice in &mut self.choices {
            choice.validate(hidden)?;
            if !seen.insert(choice.control_id.clone()) {
                return Err("a player choice control_id must be unique");
            }
        }
        Ok(self)
    }

    /// The choice for one control, if the player offers it.
    pub fn choice_for(&self, control_id: &str) -> Option<&WatchPlayerChoice> {
        self.choices.iter().find(|c| c.control_id == control_id)
    }
}

impl WatchPlayerChoice {
    fn validate(&mut self, hidden: fn(char) -> bool) -> Result<(), &'static str> {
        check_id(&self.control_id)?;
        if self.options.is_empty() || self.options.len() > MAX_CHOICE_OPTIONS {
            return Err("a player choice offers 1 to 64 options");
        }
        let mut seen = std::collections::HashSet::new();
        for option in &mut self.options {
            option.label = checked_label_up_to(&option.label, MAX_CHOICE_LABEL_CHARS, hidden)?;
            check_id(&option.id)?;
            if !seen.insert(option.id.clone()) {
                return Err("a player option id must be unique within its choice");
            }
        }
        if let Some(selected) = &self.selected_id
            && !self.options.iter().any(|o| &o.id == selected)
        {
            return Err("a player choice's selected_id is not one of its options");
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hidden(c: char) -> bool {
        c.is_control() || c == '\u{202E}'
    }

    fn choice(control: &str, ids: &[&str]) -> WatchPlayerChoice {
        WatchPlayerChoice {
            control_id: control.into(),
            selected_id: None,
            options: ids
                .iter()
                .map(|id| UiOption {
                    id: (*id).into(),
                    label: format!(" {id} "),
                })
                .collect(),
        }
    }

    #[test]
    fn a_single_option_is_allowed_and_labels_are_trimmed() {
        let player = WatchPlayer {
            choices: vec![choice("cc", &["off"])],
            ..Default::default()
        };
        let ok = player.validate(hidden).unwrap();
        assert_eq!(ok.choices[0].options[0].label, "off");
    }

    #[test]
    fn caps_and_duplicates_are_refused() {
        let many = |n: usize| (0..n).map(|i| format!("o{i}")).collect::<Vec<_>>();
        let ids = many(MAX_CHOICE_OPTIONS + 1);
        let refs: Vec<&str> = ids.iter().map(String::as_str).collect();
        let big = WatchPlayer {
            choices: vec![choice("cc", &refs)],
            ..Default::default()
        };
        assert!(big.validate(hidden).is_err());
        let twice = WatchPlayer {
            choices: vec![choice("cc", &["a"]), choice("cc", &["b"])],
            ..Default::default()
        };
        assert!(twice.validate(hidden).is_err());
    }
}
