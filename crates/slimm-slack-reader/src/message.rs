// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One message of an export in the shape the copy reads messages in.

use serde_json::{Map, Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound::{list, text};
use slimm_discord::time::iso;

use crate::numbers::{in_channel_too, message as number, ms_of, timeless};
use crate::words::{Names, cut, decoded, from_mrkdwn, link, person, plain, title, without_key};
use crate::{blocks, emoji};

/// Slack's own lines about a channel. They are not said by anybody, so they are only counted.
const SYSTEM: [&str; 36] = [
    "channel_join",
    "channel_leave",
    "channel_topic",
    "channel_purpose",
    "channel_name",
    "channel_archive",
    "channel_unarchive",
    "channel_convert_to_private",
    "channel_convert_to_public",
    "channel_posting_permissions",
    "channel_canvas_updated",
    "group_join",
    "group_leave",
    "group_topic",
    "group_purpose",
    "group_name",
    "group_archive",
    "group_unarchive",
    "pinned_item",
    "unpinned_item",
    "bot_add",
    "bot_remove",
    "bot_enable",
    "bot_disable",
    "app_conversation_join",
    "app_conversation_leave",
    "huddle_thread",
    "sh_room_created",
    "sh_room_shared",
    "reminder_add",
    "reminder_delete",
    "file_mention",
    "ekm_access_denied",
    "document_mention",
    "joiner_notification",
    "joiner_notification_for_inviter",
];

/// Slack cuts what is longer.
const LONGEST_TEXT: usize = 40_000;

/// Why something in the file is no message here.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum LeftOut {
    System,
    /// What a message said before it was edited, or a deleted one that Slack kept.
    Earlier,
    Unreadable,
}

/// A message for one place: the channel, or a thread in it.
#[derive(Debug, Clone, PartialEq)]
pub struct Said {
    pub number: Snowflake,
    /// Its own time, for one that a thread hangs off.
    pub ts: Option<String>,
    /// The time of the first message of the thread it stands in.
    pub thread: Option<String>,
    /// What the thread is called that hangs off it.
    pub title: Option<String>,
    pub body: Map<String, Value>,
    pub is_pinned: bool,
}

/// The address of a file as a message shows it, and the whole of it with the key to the
/// workspace's files, which never leaves the index.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    pub address: String,
    pub whole: String,
}

/// What of a message does not stand in it.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Beside {
    /// Files Slack does not hand out any more.
    pub files_gone: u64,
    pub links: Vec<Link>,
}

/// `value` as it is said here: once, or twice when a thread's answer was also sent to its channel.
pub fn read(value: &Value, channel: &str, names: &Names) -> Result<(Vec<Said>, Beside), LeftOut> {
    let subtype = value["subtype"].as_str().unwrap_or("");
    if SYSTEM.contains(&subtype) {
        return Err(LeftOut::System);
    }
    if matches!(
        subtype,
        "message_changed" | "message_deleted" | "tombstone" | "message_replied"
    ) {
        return Err(LeftOut::Earlier);
    }
    if value["type"].as_str().is_some_and(|kind| kind != "message") {
        return Err(LeftOut::System);
    }
    let ts = value["ts"].as_str().ok_or(LeftOut::Unreadable)?;
    let own = number(channel, ts).ok_or(LeftOut::Unreadable)?;
    let mut beside = Beside::default();
    let mut body = body(value, subtype, names, &mut beside);
    let root = value["thread_ts"]
        .as_str()
        .filter(|root| ms_of(root).is_some());
    let answers = root.filter(|root| *root != ts);
    let has_answers =
        value["reply_count"].as_u64().unwrap_or(0) > 0 || !list(&value["replies"]).is_empty();
    let is_pinned = !list(&value["pinned_to"]).is_empty();
    let mut said = Vec::with_capacity(1);
    if let Some(root) = answers {
        let is_in_channel = matches!(subtype, "thread_broadcast" | "reply_broadcast");
        if is_in_channel {
            let mut shown = body.clone();
            if let Some(first) = number(channel, root) {
                shown.insert("type".to_owned(), json!(19));
                shown.insert(
                    "message_reference".to_owned(),
                    json!({ "message_id": first }),
                );
            }
            said.push(Said {
                number: in_channel_too(own),
                ts: None,
                thread: None,
                title: None,
                body: shown,
                is_pinned: false,
            });
        }
        body.insert("type".to_owned(), json!(0));
    }
    let begins_thread = answers.is_none() && (has_answers || root == Some(ts));
    said.push(Said {
        number: own,
        ts: begins_thread.then(|| ts.to_owned()),
        thread: answers.map(str::to_owned),
        title: begins_thread.then(|| title(value["text"].as_str().unwrap_or(""), names)),
        body,
        is_pinned,
    });
    Ok((said, beside))
}

fn body(value: &Value, subtype: &str, names: &Names, beside: &mut Beside) -> Map<String, Value> {
    let mut content = content(value, subtype, names);
    content = cut(content, LONGEST_TEXT);
    let mut attachments = Vec::new();
    let old_file = [value["file"].clone()];
    let files = match list(&value["files"]) {
        [] if value["file"].is_object() => &old_file[..],
        files => files,
    };
    for file in files {
        match read_file(file) {
            Shared::Stored(file, link) => {
                attachments.push(file);
                beside.links.extend(link);
            }
            Shared::Elsewhere(link) => add_line(&mut content, &link),
            Shared::Gone(name) => {
                beside.files_gone += 1;
                add_line(
                    &mut content,
                    &format!("_{} is no longer at Slack_", plain(&name, false)),
                );
            }
        }
    }
    let embeds: Vec<Value> = list(&value["attachments"])
        .iter()
        .filter_map(|card| read_card(card, names))
        .collect();
    if content.trim().is_empty() && attachments.is_empty() && embeds.is_empty() {
        content = "_a message without words_".to_owned();
    }
    let mut body = Map::new();
    body.insert("type".to_owned(), json!(0));
    body.insert("content".to_owned(), json!(content));
    author(value, &mut body, names);
    let edited = value["edited"]["ts"].as_str().and_then(ms_of);
    for (name, part) in [
        ("edited_timestamp", edited.map(|ms| json!(iso(ms)))),
        ("attachments", some(attachments)),
        ("embeds", some(embeds)),
        ("reactions", some(reactions(&value["reactions"]))),
    ] {
        body.extend(part.map(|part| (name.to_owned(), part)));
    }
    body
}

fn some(items: Vec<Value>) -> Option<Value> {
    (!items.is_empty()).then_some(Value::Array(items))
}

fn add_line(content: &mut String, line: &str) {
    if !content.is_empty() {
        content.push('\n');
    }
    content.push_str(line);
}

fn content(value: &Value, subtype: &str, names: &Names) -> String {
    let built = blocks::render(&value["blocks"], names);
    if !built.is_empty() {
        return built;
    }
    let words = match subtype {
        "file_comment" => text(&value["comment"]["comment"]).or_else(|| text(&value["text"])),
        _ => text(&value["text"]),
    };
    // Uploads used to come with a line in Slack's words, which the file itself makes needless.
    let is_notice = subtype == "file_share"
        && words
            .as_ref()
            .is_some_and(|w| w.starts_with("<@") && w.contains("> uploaded a file:"));
    let words = words.filter(|_| !is_notice).unwrap_or_default();
    let written = from_mrkdwn(&words, names);
    match subtype {
        "me_message" if !written.is_empty() => format!("_{written}_"),
        _ => written,
    }
}

/// Who said it: somebody of the workspace, or an app under whatever name it took.
fn author(value: &Value, body: &mut Map<String, Value>, names: &Names) {
    let is_comment = value["subtype"] == "file_comment";
    let user = match is_comment {
        true => text(&value["comment"]["user"]).or_else(|| text(&value["user"])),
        false => text(&value["user"]),
    };
    let shown = text(&value["username"]).or_else(|| text(&value["bot_profile"]["name"]));
    if let Some(user) = &user
        && (names.people.contains_key(user) || value["bot_id"].is_null())
        && (value["bot_id"].is_null() || shown.is_none())
    {
        let number = names.people.get(user).map(|known| known.number);
        let number = number.unwrap_or_else(|| crate::numbers::person(user));
        let profile = &value["user_profile"];
        let name = text(&profile["display_name"]).or_else(|| text(&profile["real_name"]));
        body.insert(
            "author".to_owned(),
            json!({
                "id": number,
                "username": text(&profile["name"]).unwrap_or_else(|| user.to_lowercase()),
                "global_name": name.unwrap_or_else(|| "Somebody at Slack".to_owned()),
            }),
        );
        return;
    }
    let name = shown.map_or_else(|| "App".to_owned(), |name| decoded(&name));
    let id = text(&value["bot_id"])
        .or(user)
        .unwrap_or_else(|| name.clone());
    let number = timeless("app", &id);
    body.insert(
        "author".to_owned(),
        json!({ "id": number, "username": name, "bot": true }),
    );
    body.insert("webhook_id".to_owned(), json!(number));
}

fn reactions(value: &Value) -> Vec<Value> {
    let read = |reaction: &Value| {
        let name = text(&reaction["name"])?;
        // The list of people can be cut short, and the number is right.
        let named = list(&reaction["users"]).len() as u64;
        let count = reaction["count"].as_u64().unwrap_or(0).max(named);
        let emoji = match emoji::standard(&name) {
            Some(emoji) => json!({ "id": null, "name": emoji }),
            None => json!({ "id": own_emoji(&name), "name": name }),
        };
        (count > 0).then(|| json!({ "emoji": emoji, "count": count.min(1_000_000) }))
    };
    list(value).iter().filter_map(read).collect()
}

/// The number of a workspace's own emoji. The export has no pictures of them, so whoever fills a
/// Space can only look for one of the same name.
pub fn own_emoji(name: &str) -> Snowflake {
    timeless("emoji", &emoji::own_name(name))
}

enum Shared {
    Stored(Value, Option<Link>),
    /// A link to where it is.
    Elsewhere(String),
    Gone(String),
}

fn read_file(file: &Value) -> Shared {
    let name = text(&file["name"]).or_else(|| text(&file["title"]));
    let name = name.map_or_else(|| "file".to_owned(), |name| decoded(&name));
    let is_elsewhere = file["is_external"] == true || file["mode"] == "external";
    let address = [&file["url_private_download"], &file["url_private"]];
    let address = address.into_iter().find_map(text);
    if is_elsewhere {
        let address = text(&file["url_private"]).or(address);
        return match address {
            Some(address) => Shared::Elsewhere(link(&address, &name)),
            None => Shared::Gone(name),
        };
    }
    let is_gone = matches!(file["mode"].as_str(), Some("tombstone" | "hidden_by_limit"));
    let (false, Some(address)) = (is_gone, address) else {
        return Shared::Gone(name);
    };
    let bare = address.split('?').next().unwrap_or("").to_owned();
    let id = text(&file["id"]).unwrap_or_else(|| bare.clone());
    let stored = json!({
        "id": timeless("file", &id),
        "filename": name,
        "size": file["size"].as_u64().unwrap_or(0),
        "url": bare,
    });
    let link = (bare != address).then_some(Link {
        address: bare,
        whole: address,
    });
    Shared::Stored(stored, link)
}

/// A card an app built. What Slack made of a link is left out, because a Space makes its own.
fn read_card(card: &Value, names: &Names) -> Option<Value> {
    let is_quote = card["is_msg_unfurl"] == true || card["is_share"] == true;
    let is_preview = !card["from_url"].is_null() || !card["original_url"].is_null();
    if is_preview && !is_quote {
        return None;
    }
    let written = |name: &str| text(&card[name]).map(|words| from_mrkdwn(&words, names));
    let shown = |name: &str| text(&card[name]).map(|words| decoded(&words));
    let web = |name: &str| {
        let url = card[name]
            .as_str()
            .filter(|url| url.starts_with("https://"));
        url.map(|url| without_key(url).to_owned())
    };
    let built = blocks::render(&card["blocks"], names);
    let quoted = blocks::render(&card["message_blocks"][0]["message"]["blocks"], names);
    let words = [built, quoted].into_iter().find(|words| !words.is_empty());
    let words = words.or_else(|| written("text"));
    let words = match (written("pretext"), words) {
        (Some(before), Some(words)) => Some(format!("{before}\n{words}")),
        (before, words) => before.or(words),
    };
    let fields: Vec<Value> = list(&card["fields"])
        .iter()
        .map(|field| {
            let value = text(&field["value"]).unwrap_or_default();
            json!({ "name": decoded(field["title"].as_str().unwrap_or("")),
                "value": from_mrkdwn(&value, names), "inline": field["short"] == true })
        })
        .collect();
    // Somebody's words that were shared. Who said them is a mention, which goes when they are removed.
    let sharer = card["author_id"].as_str().filter(|_| is_quote);
    let sharer = sharer.filter(|id| names.people.contains_key(*id));
    let words = match sharer {
        Some(id) => Some(
            [Some(person(names, id, None)), words]
                .into_iter()
                .flatten()
                .collect::<Vec<_>>()
                .join("\n"),
        ),
        None => words,
    };
    let words = words.map(|words| cut(words, LONGEST_TEXT));
    let title = shown("title");
    let image = web("image_url");
    if title.is_none() && words.is_none() && fields.is_empty() && image.is_none() {
        return shown("fallback")
            .map(|words| json!({ "type": "rich", "description": plain(&words, true) }));
    }
    let ts = &card["ts"];
    let seconds = ts
        .as_i64()
        .or_else(|| ts.as_str()?.split('.').next()?.parse().ok());
    let mut read = json!({ "type": "rich" });
    let picture = |url: String| json!({ "url": url });
    for (name, part) in [
        ("title", title.map(Value::from)),
        (
            "url",
            web("title_link")
                .or_else(|| web("from_url"))
                .map(Value::from),
        ),
        ("description", words.map(Value::from)),
        (
            "color",
            text(&card["color"])
                .and_then(|color| color_of(&color))
                .map(Value::from),
        ),
        (
            "author",
            shown("author_name")
                .filter(|_| sharer.is_none())
                .map(|name| json!({ "name": name, "url": web("author_link") })),
        ),
        (
            "footer",
            shown("footer").map(|text| json!({ "text": text })),
        ),
        (
            "timestamp",
            seconds
                .filter(|s| (1..4_000_000_000).contains(s))
                .map(|s| json!(iso(s * 1000))),
        ),
        ("image", image.map(picture)),
        ("thumbnail", web("thumb_url").map(picture)),
        ("fields", some(fields)),
    ] {
        if let Some(part) = part {
            read[name] = part;
        }
    }
    Some(read)
}

fn color_of(color: &str) -> Option<i64> {
    match color {
        "good" => Some(0x2e_b8_86),
        "warning" => Some(0xda_a0_38),
        "danger" => Some(0xa3_02_00),
        hex => i64::from_str_radix(hex.trim_start_matches('#'), 16).ok(),
    }
}

#[cfg(test)]
mod tests;
