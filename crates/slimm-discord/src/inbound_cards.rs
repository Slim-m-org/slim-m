// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Discord's embeds as an importer reads them.

use serde_json::{Map, Value, json};

use crate::inbound::{leftovers, list, says_something, text};
use crate::time;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Field {
    pub name: String,
    pub value: String,
    pub inline: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Card {
    pub title: Option<String>,
    pub description: Option<String>,
    pub url: Option<String>,
    pub color: Option<i64>,
    pub author_name: Option<String>,
    pub author_url: Option<String>,
    pub footer: Option<String>,
    pub timestamp_ms: Option<i64>,
    pub image: Option<String>,
    pub thumbnail: Option<String>,
    pub fields: Vec<Field>,
}

/// Fields that have a column; an embed with anything else is kept whole as well.
const CARD_KNOWN: [&str; 11] = [
    "type",
    "title",
    "description",
    "url",
    "color",
    "timestamp",
    "footer",
    "author",
    "image",
    "thumbnail",
    "fields",
];

pub fn read_cards(value: &Value, keep: &mut Map<String, Value>) -> Vec<Card> {
    let embeds = list(&value["embeds"]);
    let partly = embeds.iter().any(|e| {
        !leftovers(e, &CARD_KNOWN).is_empty()
            || e["type"].as_str().is_some_and(|t| t != "rich")
            || says_something(&e["footer"]["icon_url"])
            || says_something(&e["author"]["icon_url"])
    });
    if partly {
        let kept = keep.entry("embeds").or_insert_with(|| json!([]));
        if let Value::Array(kept) = kept {
            kept.extend(embeds.iter().cloned());
        }
    }
    embeds.iter().map(read_card).collect()
}

fn read_card(e: &Value) -> Card {
    // A picture or GIF that Discord unfurled only has a thumbnail.
    let whole_picture = matches!(e["type"].as_str(), Some("image" | "gifv"));
    let thumbnail = text(&e["thumbnail"]["url"]);
    Card {
        title: text(&e["title"])
            .or_else(|| text(&e["provider"]["name"]).filter(|_| !whole_picture)),
        description: text(&e["description"]),
        url: text(&e["url"]),
        color: e["color"].as_i64().filter(|c| (0..=0xff_ffff).contains(c)),
        author_name: text(&e["author"]["name"]),
        author_url: text(&e["author"]["url"]),
        footer: text(&e["footer"]["text"]),
        timestamp_ms: e["timestamp"].as_str().and_then(time::parse),
        image: text(&e["image"]["url"]).or_else(|| thumbnail.clone().filter(|_| whole_picture)),
        thumbnail: thumbnail.filter(|_| !whole_picture),
        fields: list(&e["fields"])
            .iter()
            .map(|f| Field {
                name: text(&f["name"]).unwrap_or_default(),
                value: text(&f["value"]).unwrap_or_default(),
                inline: f["inline"].as_bool().unwrap_or(false),
            })
            .collect(),
    }
}
