// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Slack's blocks as Markdown: what people type is kept as rich text, and apps build their
//! messages from sections, headers and buttons.

use serde_json::Value;
use slimm_discord::inbound::{list, text};

use crate::emoji::drawn;
use crate::words::{
    self, Names, channel, fenced, from_mrkdwn, inline_code, link, person, plain, wrapped,
};

const DEEPEST_LIST: u64 = 8;

/// All blocks of a message; empty when none of them holds words.
pub fn render(blocks: &Value, names: &Names) -> String {
    let parts = list(blocks).iter().map(|block| one(block, names));
    let parts: Vec<String> = parts.filter(|part| !part.trim().is_empty()).collect();
    parts.join("\n")
}

fn one(block: &Value, names: &Names) -> String {
    match block["type"].as_str() {
        Some("rich_text") => rich_text(block, names),
        Some("section") => {
            let fields = list(&block["fields"]).iter();
            let all = [&block["text"]].into_iter().chain(fields);
            joined(all.map(|part| words_of(part, names)), "\n")
        }
        Some("header") => wrapped(&words_of(&block["text"], names), "**"),
        Some("markdown") => text(&block["text"]).unwrap_or_default(),
        Some("context") => {
            let all = list(&block["elements"]).iter();
            joined(all.map(|part| words_of(part, names)), " ")
        }
        Some("image") => {
            let title = text(&block["title"]["text"]).or_else(|| text(&block["alt_text"]));
            let url = text(&block["image_url"]);
            url.map_or_else(String::new, |url| link(&url, &title.unwrap_or_default()))
        }
        Some("video") => {
            let title = words_of(&block["title"], names);
            let url = text(&block["title_url"]).or_else(|| text(&block["video_url"]));
            url.map_or(title.clone(), |url| link(&url, &title))
        }
        // A button that did something in the app can do nothing here; one that opens a page can.
        Some("actions") => {
            let buttons = list(&block["elements"]).iter().filter_map(|button| {
                let label = text(&button["text"]["text"]).unwrap_or_default();
                Some(link(&text(&button["url"])?, &label))
            });
            joined(buttons, " ")
        }
        _ => String::new(),
    }
}

fn joined(parts: impl Iterator<Item = String>, between: &str) -> String {
    let parts: Vec<String> = parts.filter(|part| !part.is_empty()).collect();
    parts.join(between)
}

fn words_of(value: &Value, names: &Names) -> String {
    let Some(words) = text(&value["text"]) else {
        return String::new();
    };
    match value["type"].as_str() {
        Some("mrkdwn") => from_mrkdwn(&words, names),
        _ => plain(&words, true),
    }
}

fn rich_text(block: &Value, names: &Names) -> String {
    let mut out = String::new();
    let mut follows_list = false;
    for element in list(&block["elements"]) {
        let kind = element["type"].as_str().unwrap_or("");
        let written = match kind {
            "rich_text_preformatted" => fenced(&unstyled(element)),
            "rich_text_quote" => quoted(&inline(element, names)),
            "rich_text_list" => bullets(element, names),
            _ => inline(element, names).trim_end_matches('\n').to_owned(),
        };
        let is_list = kind == "rich_text_list";
        if written.is_empty() {
            continue;
        }
        if !out.is_empty() {
            // Without an empty line what comes after a list would belong to its last point.
            out.push_str(if follows_list && !is_list {
                "\n\n"
            } else {
                "\n"
            });
        }
        follows_list = is_list;
        out.push_str(&written);
    }
    out
}

fn quoted(text: &str) -> String {
    let lines = text.trim_end_matches('\n').split('\n');
    let lines: Vec<String> = lines.map(|line| format!("> {line}")).collect();
    lines.join("\n")
}

fn bullets(element: &Value, names: &Names) -> String {
    let indent = element["indent"].as_u64().unwrap_or(0).min(DEEPEST_LIST) as usize;
    let is_ordered = element["style"] == "ordered";
    let first = element["offset"].as_u64().unwrap_or(0).min(1_000_000) as usize + 1;
    let items = list(&element["elements"]).iter().enumerate();
    let lines = items.map(|(n, item)| {
        let mark = match is_ordered {
            true => format!("{}.", first + n),
            false => "-".to_owned(),
        };
        let pad = " ".repeat(indent * if is_ordered { 3 } else { 2 });
        let words = inline(item, names).trim_end().replace('\n', " ");
        let line = format!("{pad}{mark} {words}");
        match element["border"].as_u64() {
            Some(1..) => format!("> {line}"),
            _ => line,
        }
    });
    lines.collect::<Vec<_>>().join("\n")
}

/// The words of code, where nothing has a style.
fn unstyled(element: &Value) -> String {
    let parts = list(&element["elements"]).iter();
    let parts = parts.filter_map(|part| text(&part["text"]).or_else(|| text(&part["url"])));
    parts.collect()
}

fn inline(element: &Value, names: &Names) -> String {
    let mut out = String::new();
    for part in list(&element["elements"]) {
        let at_start = out.is_empty() || out.ends_with('\n');
        let written = span(part, names, at_start);
        let marks = out.bytes().rev().take_while(|b| b"*~_".contains(b)).count();
        // Two bold pieces side by side would run into one mark of four.
        if marks > 0 && written.starts_with(['*', '~', '_']) {
            out.push('\u{200b}');
        }
        out.push_str(&written);
    }
    out
}

fn span(part: &Value, names: &Names, at_start: bool) -> String {
    let field = |name: &str| part[name].as_str();
    let id = |name: &str| part[name].as_str().unwrap_or("");
    let is = |style: &str| part["style"][style] == true;
    let written = match field("type") {
        Some("text") if is("code") => inline_code(id("text")),
        Some("text") => plain(id("text"), at_start),
        Some("link") => link(id("url"), id("text")),
        Some("user") => person(names, id("user_id"), None),
        Some("channel") => channel(names, id("channel_id"), None),
        Some("usergroup") => "\\@group".to_owned(),
        Some("broadcast") => format!("@{}", field("range").unwrap_or("channel")),
        Some("emoji") => match field("unicode") {
            Some(points) if !drawn(points).is_empty() => drawn(points),
            _ => words::emoji(id("name")),
        },
        Some("date") => match part["timestamp"].as_i64() {
            Some(seconds) => format!("<t:{seconds}:f>"),
            None => plain(id("fallback"), at_start),
        },
        Some("color") => plain(id("value"), at_start),
        _ => plain(id("text"), at_start),
    };
    if is("code") {
        return written;
    }
    [("strike", "~~"), ("italic", "_"), ("bold", "**")]
        .iter()
        .filter(|(style, _)| is(style))
        .fold(written, |text, (_, mark)| styled(&text, mark))
}

/// A style ends with its line in Markdown.
fn styled(text: &str, mark: &str) -> String {
    let lines: Vec<String> = text.split('\n').map(|line| wrapped(line, mark)).collect();
    lines.join("\n")
}

#[cfg(test)]
mod tests {
    use serde_json::json;
    use slimm_discord::ids::Snowflake;

    use super::*;
    use crate::words::Named;

    fn names() -> Names {
        Names {
            people: [("U1".to_owned(), named(11))].into(),
            channels: [("C1".to_owned(), named(22))].into(),
            ..Names::default()
        }
    }

    fn named(number: u64) -> Named {
        Named {
            number: Snowflake(number),
            name: String::new(),
        }
    }

    fn section(elements: Value) -> Value {
        json!({ "type": "rich_text_section", "elements": elements })
    }

    #[test]
    fn what_people_type_keeps_its_shape() {
        let text =
            |text: &str, style: Value| json!({ "type": "text", "text": text, "style": style });
        let blocks = json!([{ "type": "rich_text", "elements": [
            section(json!([
                text("Hi ", json!({})),
                { "type": "user", "user_id": "U1" },
                text(" bold ", json!({ "bold": true })),
                text("both", json!({ "bold": true, "italic": true })),
                text("a*b", json!({ "code": true })),
                { "type": "link", "url": "https://a.example", "text": "page" },
                { "type": "channel", "channel_id": "C1" },
                { "type": "emoji", "name": "wave", "unicode": "1f44b-1f3fc" },
                { "type": "emoji", "name": "party-parrot" },
                { "type": "broadcast", "range": "here" },
                text("\n", json!({})),
            ])),
            { "type": "rich_text_list", "style": "bullet", "indent": 0, "elements": [
                section(json!([text("one", json!({}))])) ] },
            { "type": "rich_text_list", "style": "ordered", "indent": 1, "offset": 2, "elements": [
                section(json!([text("three", json!({ "strike": true }))])) ] },
            { "type": "rich_text_quote", "elements": [text("said\ntwice", json!({}))] },
            { "type": "rich_text_preformatted", "elements": [text("let x = *y;", json!({}))] },
        ] }]);
        let wanted = "Hi <@11> **bold** **_both_**`a*b`[page](https://a.example)<#22>\u{1f44b}\u{1f3fc}:party-parrot:@here\n\
            - one\n   3. ~~three~~\n\n> said\n> twice\n```\nlet x = *y;\n```";
        assert_eq!(render(&blocks, &names()), wanted);
    }

    #[test]
    fn what_apps_build_is_words_and_links() {
        let blocks = json!([
            { "type": "header", "text": { "type": "plain_text", "text": "Build *7*" } },
            { "type": "section", "text": { "type": "mrkdwn", "text": "*ok* for <@U1>" },
              "fields": [{ "type": "mrkdwn", "text": "_fast_" }] },
            { "type": "divider" },
            { "type": "image", "image_url": "https://a.example/i.png", "alt_text": "chart" },
            { "type": "actions", "elements": [
                { "type": "button", "text": { "type": "plain_text", "text": "Open" }, "url": "https://a.example" },
                { "type": "button", "text": { "type": "plain_text", "text": "Retry" } } ] },
        ]);
        let wanted = "**Build \\*7\\***\n**ok** for <@11>\n_fast_\n[chart](https://a.example/i.png)\n[Open](https://a.example)";
        assert_eq!(render(&blocks, &names()), wanted);
        assert_eq!(render(&json!([{ "type": "new_kind" }]), &names()), "");
    }
}
