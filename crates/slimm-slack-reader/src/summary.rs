// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What an export holds, for whoever decides about it, and what of it stays behind.

use serde_json::{Value, json};

/// Counts of what was read.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Summary {
    pub workspace: String,
    pub channels: u64,
    pub archived: u64,
    pub private_channels: u64,
    pub people: u64,
    pub messages: u64,
    pub threads: u64,
    pub files: u64,
    /// Files Slack does not hand out any more.
    pub files_gone: u64,
    pub oldest_ms: Option<i64>,
    pub newest_ms: Option<i64>,
    /// Conversations between single people, which are not read.
    pub direct: u64,
    pub system: u64,
    pub earlier: u64,
    pub unreadable: u64,
    pub canvases: u64,
}

macro_rules! numbers {
    ($($field:ident),+) => {
        impl Summary {
            pub fn to_json(&self) -> Value {
                json!({ "workspace": self.workspace, "oldest_ms": self.oldest_ms,
                    "newest_ms": self.newest_ms, $(stringify!($field): self.$field),+ })
            }

            pub fn from_json(value: &Value) -> Self {
                Self {
                    workspace: value["workspace"].as_str().unwrap_or("").to_owned(),
                    oldest_ms: value["oldest_ms"].as_i64(),
                    newest_ms: value["newest_ms"].as_i64(),
                    $($field: value[stringify!($field)].as_u64().unwrap_or(0)),+
                }
            }
        }
    };
}
numbers!(
    channels,
    archived,
    private_channels,
    people,
    messages,
    threads,
    files,
    files_gone,
    direct,
    system,
    earlier,
    unreadable,
    canvases
);

impl Summary {
    /// What the report says beside what the copy itself finds: kind, subject, words and how many.
    pub fn findings(&self) -> Vec<(&'static str, &'static str, &'static str, i64)> {
        let all = [
            (
                "slack_direct",
                "direct messages",
                "conversations between single people are never copied",
                self.direct,
            ),
            (
                "slack_system",
                "messages",
                "lines by Slack itself, such as who joined, were left out",
                self.system,
            ),
            (
                "slack_earlier",
                "messages",
                "deleted messages and earlier versions of edited ones were left out",
                self.earlier,
            ),
            (
                "slack_unreadable",
                "messages",
                "were damaged in the export",
                self.unreadable,
            ),
            (
                "slack_files_gone",
                "files",
                "Slack does not hand them out any more; the message names them",
                self.files_gone,
            ),
            (
                "slack_canvases",
                "canvases",
                "slim-m has no place for them",
                self.canvases,
            ),
        ];
        let found = all.into_iter().filter(|(.., count)| *count > 0);
        found
            .map(|(kind, subject, words, count)| (kind, subject, words, count as i64))
            .collect()
    }
}

/// The workspace's name from a file such as `Harbour Slack export Jan 1 2024 - Feb 1 2024.zip`,
/// which is the only place an export says it.
pub fn workspace_of(file_name: &str) -> Option<String> {
    let (name, _) = file_name.split_once(" Slack export")?;
    let name: String = name.chars().filter(|c| !c.is_control()).take(64).collect();
    let name = name.trim().to_owned();
    (!name.is_empty()).then_some(name)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_file_says_whose_it_is() {
        let name = workspace_of("Harbour Slack export Jan 1 2024 - Feb 1 2024.zip");
        assert_eq!(name.as_deref(), Some("Harbour"));
        assert_eq!(workspace_of("export.zip"), None);
    }

    #[test]
    fn counts_come_back_as_they_were_written() {
        let summary = Summary {
            messages: 7,
            oldest_ms: Some(-3),
            workspace: "a".into(),
            ..Summary::default()
        };
        assert_eq!(Summary::from_json(&summary.to_json()), summary);
    }
}
