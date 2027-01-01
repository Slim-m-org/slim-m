// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's messages as an importer reads them. Only the id is required; a
//! field that is missing, null or of another type reads as absent, and what
//! slim-m has no place for is collected in `keep` instead of being dropped.

use serde_json::{Map, Value, json};

use crate::ids::Snowflake;
use crate::inbound_cards::{Card, read_cards};
use crate::inbound_text::{layout_text, link_buttons, system_line};
use crate::time;

const REPLY: i64 = 19;
const THREAD_CREATED: i64 = 18;
/// A message a bot wrote as the answer to a command or a context menu.
const ANSWERS: [i64; 2] = [20, 23];
pub const THREAD_STARTER: i64 = 21;
/// The format of a sticker that is an animated vector drawing.
pub const LOTTIE: i64 = 3;
/// Under which keys the stickers of a message, and of what it forwards, are kept.
pub const STICKERS: &str = "sticker_items";
pub const FORWARDED_STICKERS: &str = "forwarded_sticker_items";
const FORWARD: i64 = 1;
/// Flags that something else here already says: a thread, voice, forward, layout.
const FLAGS_SAID: i64 = 1 << 5 | 1 << 13 | 1 << 14 | 1 << 15;

pub fn id(value: &Value) -> Option<Snowflake> {
    match value {
        Value::String(text) => Snowflake::parse(text),
        Value::Number(number) => number.as_u64().map(Snowflake),
        _ => None,
    }
}

pub fn text(value: &Value) -> Option<String> {
    value.as_str().filter(|t| !t.is_empty()).map(str::to_owned)
}

pub fn list(value: &Value) -> &[Value] {
    value.as_array().map_or(&[], Vec::as_slice)
}

/// Whether a value says anything: null, false, 0 and empty ones do not.
pub fn says_something(value: &Value) -> bool {
    match value {
        Value::Null | Value::Bool(false) => false,
        Value::Bool(true) => true,
        Value::Number(number) => number.as_f64() != Some(0.0),
        Value::String(text) => !text.is_empty(),
        Value::Array(items) => !items.is_empty(),
        Value::Object(fields) => !fields.is_empty(),
    }
}

/// The fields of `value` that are not in `known` and say something.
pub fn leftovers(value: &Value, known: &[&str]) -> Map<String, Value> {
    let fields = value.as_object().into_iter().flatten();
    fields
        .filter(|(name, value)| !known.contains(&name.as_str()) && says_something(value))
        .map(|(name, value)| (name.clone(), value.clone()))
        .collect()
}

/// Who a person, bot or webhook is, as far as a message says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub id: Snowflake,
    pub username: String,
    /// Only bots still have one.
    pub discriminator: Option<String>,
    pub global_name: Option<String>,
    pub avatar: Option<String>,
    pub bot: bool,
    pub webhook: bool,
}

impl Person {
    pub fn read(value: &Value) -> Option<Self> {
        Some(Self {
            id: id(&value["id"])?,
            username: text(&value["username"]).unwrap_or_else(|| "unknown".to_owned()),
            discriminator: text(&value["discriminator"])
                .filter(|d| !d.trim_matches('0').is_empty()),
            global_name: text(&value["global_name"]),
            avatar: text(&value["avatar"]),
            bot: value["bot"].as_bool().unwrap_or(false),
            webhook: false,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Voice {
    pub duration_ms: i64,
    /// Up to 256 points, as Discord sends them.
    pub waveform: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct File {
    pub id: Snowflake,
    /// An address, or a path in the file store for a sticker.
    pub from: From,
    pub filename: String,
    pub size: u64,
    pub spoiler: bool,
    pub voice: Option<Voice>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum From {
    Address(String),
    Sticker(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reaction {
    /// Set for a server's own emoji.
    pub emoji: Option<Snowflake>,
    pub name: String,
    pub count: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Poll {
    pub question: String,
    /// Each answer with its votes.
    pub options: Vec<(String, i64)>,
    /// Whether everybody may pick several answers.
    pub multiple: bool,
    pub closes_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Forward {
    pub channel: Snowflake,
    pub message: Snowflake,
    pub content: String,
    pub written_ms: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Message {
    pub id: Snowflake,
    pub kind: i64,
    pub author: Option<Person>,
    /// In Discord's markup; a line slim-m writes for it where Discord draws one.
    pub content: String,
    pub edited_ms: Option<i64>,
    pub reply_to: Option<Snowflake>,
    /// The thread this message started or announced.
    pub thread: Option<Snowflake>,
    pub files: Vec<File>,
    pub cards: Vec<Card>,
    pub reactions: Vec<Reaction>,
    pub poll: Option<Poll>,
    pub forward: Option<Forward>,
    /// Buttons that only open a page, by row: label and address.
    pub links: Vec<Vec<(String, String)>>,
    pub pinned: bool,
    pub keep: Map<String, Value>,
}

const KNOWN: [&str; 30] = [
    "id",
    "channel_id",
    "guild_id",
    "author",
    "member",
    "content",
    "timestamp",
    "edited_timestamp",
    "mentions",
    "mention_roles",
    "mention_channels",
    "mention_everyone",
    "attachments",
    "embeds",
    "reactions",
    "nonce",
    "pinned",
    "webhook_id",
    // Kept with the webhook, which every message of one repeats.
    "application_id",
    "type",
    "flags",
    "message_reference",
    "message_snapshots",
    "referenced_message",
    "thread",
    "components",
    "poll",
    "sticker_items",
    // How far down a thread it stands, and whether it was read aloud.
    "position",
    "tts",
];

impl Message {
    pub fn read(value: &Value) -> Option<Self> {
        let kind = value["type"].as_i64().unwrap_or(0);
        let mut keep = leftovers(value, &KNOWN);
        let reference = &value["message_reference"];
        let snapshot = &value["message_snapshots"][0]["message"];
        let forwards = reference["type"].as_i64() == Some(FORWARD) && snapshot.is_object();
        let mut files = read_files(value, &mut keep);
        if forwards {
            files.extend(read_files(snapshot, &mut keep));
        }
        read_stickers(&value["sticker_items"], &mut files);
        keep_stickers(value, STICKERS, &mut keep);
        if forwards {
            read_stickers(&snapshot["sticker_items"], &mut files);
            keep_stickers(snapshot, FORWARDED_STICKERS, &mut keep);
        }
        let mut cards = read_cards(value, &mut keep);
        if forwards {
            cards.extend(read_cards(snapshot, &mut keep));
        }
        let written = value["content"].as_str().unwrap_or("");
        let content = match kind {
            0 | REPLY | THREAD_STARTER => written.to_owned(),
            _ if ANSWERS.contains(&kind) => written.to_owned(),
            _ => system_line(kind, written, value),
        };
        let laid_out = layout_text(&value["components"]);
        let links = link_buttons(&value["components"]);
        keep_rest(value, kind, &mut keep);
        Some(Self {
            id: id(&value["id"])?,
            kind,
            author: read_author(value),
            content: with_sticker_line(
                if content.is_empty() {
                    laid_out
                } else {
                    content
                },
                &value["sticker_items"],
            ),
            edited_ms: value["edited_timestamp"].as_str().and_then(time::parse),
            reply_to: (kind == REPLY || ANSWERS.contains(&kind))
                .then(|| id(&reference["message_id"]))
                .flatten(),
            thread: read_thread(value, kind),
            files,
            cards,
            reactions: list(&value["reactions"])
                .iter()
                .filter_map(read_reaction)
                .collect(),
            poll: read_poll(&value["poll"]),
            forward: forwards
                .then(|| read_forward(reference, snapshot, value))
                .flatten(),
            links,
            pinned: value["pinned"].as_bool().unwrap_or(false),
            keep,
        })
    }
}

/// The parts that are read into columns only partly, so the whole goes along.
fn keep_rest(value: &Value, kind: i64, keep: &mut Map<String, Value>) {
    if !matches!(kind, 0 | REPLY | THREAD_STARTER) {
        keep.insert("type".to_owned(), json!(kind));
    }
    let flags = value["flags"].as_i64().unwrap_or(0);
    if flags & !FLAGS_SAID != 0 {
        keep.insert("flags".to_owned(), json!(flags));
    }
    if says_something(&value["components"]) {
        keep.insert("components".to_owned(), value["components"].clone());
    }
    let poll = &value["poll"];
    let emoji = list(&poll["answers"])
        .iter()
        .any(|a| !a["poll_media"]["emoji"].is_null());
    if emoji {
        keep.insert("poll".to_owned(), poll.clone());
    }
    let bursts = list(&value["reactions"])
        .iter()
        .any(|r| r["count_details"]["burst"].as_i64().unwrap_or(0) > 0);
    if bursts {
        keep.insert("reactions".to_owned(), value["reactions"].clone());
    }
}

fn read_author(value: &Value) -> Option<Person> {
    let mut person = Person::read(&value["author"])?;
    // A message sent by an application through its webhook keeps the application's own id.
    let is_hook = id(&value["webhook_id"]).is_some_and(|webhook| webhook == person.id);
    person.webhook = is_hook && !is_answer(value);
    Some(person)
}

/// Whether a bot said this because somebody used it. The number of its webhook can be its own then.
fn is_answer(value: &Value) -> bool {
    let kind = value["type"].as_i64().unwrap_or(0);
    ANSWERS.contains(&kind)
        || ["interaction", "interaction_metadata"]
            .iter()
            .any(|part| value[part].is_object())
}

fn read_thread(value: &Value, kind: i64) -> Option<Snowflake> {
    if kind == THREAD_CREATED {
        return id(&value["message_reference"]["channel_id"]);
    }
    id(&value["thread"]["id"]).filter(|_| kind != THREAD_STARTER)
}

const FILE_KNOWN: [&str; 14] = [
    "id",
    "filename",
    "size",
    "url",
    "proxy_url",
    "content_type",
    "width",
    "height",
    "placeholder",
    "placeholder_version",
    "content_scan_version",
    "duration_secs",
    "waveform",
    "ephemeral",
];

fn read_files(value: &Value, keep: &mut Map<String, Value>) -> Vec<File> {
    let mut files = Vec::new();
    for at in list(&value["attachments"]) {
        let (Some(id), Some(url)) = (id(&at["id"]), text(&at["url"])) else {
            continue;
        };
        let rest = leftovers(at, &FILE_KNOWN);
        if !rest.is_empty() {
            let all = keep.entry("attachments").or_insert_with(|| json!({}));
            all[id.to_string()] = Value::Object(rest);
        }
        let filename = text(&at["filename"]).unwrap_or_else(|| "file".to_owned());
        files.push(File {
            id,
            from: From::Address(url),
            size: at["size"].as_u64().unwrap_or(0),
            spoiler: filename.starts_with("SPOILER_") || at["flags"].as_i64().unwrap_or(0) & 8 != 0,
            voice: read_voice(at),
            filename: filename
                .strip_prefix("SPOILER_")
                .unwrap_or(&filename)
                .to_owned(),
        });
    }
    files
}

fn read_voice(at: &Value) -> Option<Voice> {
    let seconds = at["duration_secs"].as_f64().filter(|s| *s > 0.0)?;
    let waveform = decode_base64(at["waveform"].as_str()?)?;
    Some(Voice {
        duration_ms: ((seconds * 1000.0) as i64).max(1),
        waveform,
    })
}

/// Standard base64; this crate has no other use for a codec.
fn decode_base64(text: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(text.len() * 3 / 4);
    let (mut bits, mut held) = (0u32, 0);
    for byte in text.trim_end_matches('=').bytes() {
        let digit = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'a'..=b'z' => byte - b'a' + 26,
            b'0'..=b'9' => byte - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            _ => return None,
        };
        bits = bits << 6 | u32::from(digit);
        held += 6;
        if held >= 8 {
            held -= 8;
            out.push((bits >> held) as u8);
        }
    }
    Some(out)
}

/// A sticker becomes a picture; the animated vector kind has none, so its name stands in the text.
fn read_stickers(stickers: &Value, files: &mut Vec<File>) {
    for sticker in list(stickers) {
        let Some(id) = id(&sticker["id"]) else {
            continue;
        };
        let end = match sticker["format_type"].as_i64() {
            Some(1 | 2) => "png",
            Some(4) => "gif",
            _ => continue,
        };
        let name = text(&sticker["name"]).unwrap_or_else(|| "sticker".to_owned());
        files.push(File {
            id,
            from: From::Sticker(format!("stickers/{id}.{end}")),
            filename: format!("{name}.{end}"),
            size: 0,
            spoiler: false,
            voice: None,
        });
    }
}

fn keep_stickers(value: &Value, key: &str, keep: &mut Map<String, Value>) {
    let stickers = list(&value["sticker_items"]);
    if !stickers.is_empty() {
        keep.insert(key.to_owned(), json!(stickers));
    }
}

/// The line for the stickers of a message that are no picture, in Discord's markup.
pub fn sticker_line(stickers: &Value) -> Option<String> {
    let names: Vec<String> = list(stickers)
        .iter()
        .filter(|sticker| sticker["format_type"].as_i64() == Some(LOTTIE))
        .map(|sticker| match text(&sticker["name"]) {
            Some(name) => as_typed(&name),
            None => "no name".to_owned(),
        })
        .collect();
    (!names.is_empty()).then(|| format!("Sticker: {}", names.join(", ")))
}

/// `content` with the line of its stickers at the end.
pub fn with_sticker_line(content: String, stickers: &Value) -> String {
    match sticker_line(stickers) {
        None => content,
        Some(line) if content.is_empty() => line,
        Some(line) => format!("{content}\n{line}"),
    }
}

/// A name on one line in which no character is markup here.
pub fn as_typed(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    for c in name.chars() {
        if r"\*_~|`@:[]#>".contains(c) {
            out.push('\\');
        }
        out.push(if c.is_control() { ' ' } else { c });
    }
    out
}

fn read_reaction(value: &Value) -> Option<Reaction> {
    Some(Reaction {
        emoji: id(&value["emoji"]["id"]),
        // The name of a deleted one can be missing, its number never is.
        name: match value["emoji"]["id"].is_null() {
            true => text(&value["emoji"]["name"])?,
            false => text(&value["emoji"]["name"]).unwrap_or_default(),
        },
        count: value["count"].as_i64().filter(|n| *n > 0)?,
    })
}

fn read_poll(value: &Value) -> Option<Poll> {
    let question = text(&value["question"]["text"])?;
    let counts = list(&value["results"]["answer_counts"]);
    let votes = |id: &Value| {
        let count = counts.iter().find(|c| c["id"] == *id);
        count.and_then(|c| c["count"].as_i64()).unwrap_or(0)
    };
    let options: Vec<(String, i64)> = list(&value["answers"])
        .iter()
        .map(|a| {
            let media = &a["poll_media"];
            let emoji = text(&media["emoji"]["name"]).filter(|_| media["emoji"]["id"].is_null());
            let label = [emoji, text(&media["text"])]
                .into_iter()
                .flatten()
                .collect::<Vec<_>>();
            (label.join(" "), votes(&a["answer_id"]))
        })
        .collect();
    (!options.is_empty()).then(|| Poll {
        question,
        options,
        multiple: value["allow_multiselect"].as_bool().unwrap_or(false),
        closes_ms: value["expiry"].as_str().and_then(time::parse),
    })
}

fn read_forward(reference: &Value, snapshot: &Value, value: &Value) -> Option<Forward> {
    let content = snapshot["content"].as_str().unwrap_or("");
    let written = &snapshot["timestamp"];
    Some(Forward {
        channel: id(&reference["channel_id"])?,
        message: id(&reference["message_id"]).or_else(|| id(&value["id"]))?,
        content: with_sticker_line(
            if content.is_empty() {
                layout_text(&snapshot["components"])
            } else {
                content.to_owned()
            },
            &snapshot["sticker_items"],
        ),
        written_ms: written
            .as_str()
            .and_then(time::parse)
            .or_else(|| Some(id(&value["id"])?.unix_ms() as i64))?,
    })
}
