// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Words for what Discord draws and slim-m does not: lines about the server and
//! the text inside layout components.

use serde_json::Value;

use crate::inbound::{list, text};

/// What a message of a system type says, in the voice of its author.
pub fn system_line(kind: i64, content: &str, value: &Value) -> String {
    let named = |line: &str| match content {
        "" => format!("*{line}*"),
        name => format!("*{line}: {name}*"),
    };
    match kind {
        1 => "*added somebody to the group*".to_owned(),
        2 => "*removed somebody from the group*".to_owned(),
        3 => "*started a call*".to_owned(),
        4 => named("changed the channel name"),
        5 => "*changed the channel icon*".to_owned(),
        6 => "*pinned a message to this channel*".to_owned(),
        7 => "*joined the server*".to_owned(),
        8 => "*boosted the server*".to_owned(),
        9..=11 => format!("*boosted the server to level {}*", kind - 8),
        12 => named("follows a channel here"),
        14 => "*the server left Server Discovery*".to_owned(),
        15 => "*the server is back in Server Discovery*".to_owned(),
        16 | 17 => "*the server may lose its place in Server Discovery*".to_owned(),
        18 => named("started a thread"),
        22 => "*reminder: invite people to the server*".to_owned(),
        24 => named("AutoMod acted on a message"),
        25 => "*bought or renewed a role subscription*".to_owned(),
        26 => named("premium offer"),
        27 => named("started a Stage"),
        28 => named("ended the Stage"),
        29 => "*became a speaker*".to_owned(),
        31 => named("changed the Stage topic"),
        32 => "*subscribed to an app*".to_owned(),
        36 => "*turned on security actions*".to_owned(),
        37 => "*turned off security actions*".to_owned(),
        38 => "*reported a raid*".to_owned(),
        39 => "*reported a false alarm*".to_owned(),
        44 => "*bought something*".to_owned(),
        46 => poll_result(value),
        _ => match content {
            "" => format!("*Discord message of type {kind}*"),
            said => said.to_owned(),
        },
    }
}

fn poll_result(value: &Value) -> String {
    let fields = list(&value["embeds"][0]["fields"]);
    let of = |name: &str| {
        fields
            .iter()
            .find(|f| f["name"] == name)
            .and_then(|f| text(&f["value"]))
    };
    let question = of("poll_question_text").unwrap_or_default();
    match of("victor_answer_text") {
        Some(answer) => format!("*the poll \"{question}\" ended: {answer}*"),
        None => format!("*the poll \"{question}\" ended without a winner*"),
    }
}

/// Every piece of text inside components, in reading order, one per line.
pub fn layout_text(components: &Value) -> String {
    let mut lines = Vec::new();
    collect(components, &mut lines);
    lines.join("\n")
}

fn collect(components: &Value, lines: &mut Vec<String>) {
    for part in list(components) {
        if part["type"].as_i64() == Some(10) {
            lines.extend(text(&part["content"]));
        }
        collect(&part["components"], lines);
    }
}

/// Buttons that open a page, by the row they stood in; every other button needs its bot.
pub fn link_buttons(components: &Value) -> Vec<Vec<(String, String)>> {
    let mut rows = Vec::new();
    for part in list(components) {
        if part["type"].as_i64() != Some(1) {
            rows.extend(link_buttons(&part["components"]));
            continue;
        }
        let row: Vec<_> = list(&part["components"])
            .iter()
            .filter(|b| b["type"].as_i64() == Some(2))
            .filter_map(|b| {
                let label = text(&b["label"]).or_else(|| text(&b["emoji"]["name"]));
                Some((label.unwrap_or_else(|| "Open".to_owned()), text(&b["url"])?))
            })
            .collect();
        if !row.is_empty() {
            rows.push(row);
        }
    }
    rows
}
