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

/// A gif behind a link, which Discord shows as a short silent video.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gif {
    /// The page somebody linked.
    pub link: String,
    /// Discord's own copy of the video, whose address does not run out; else [`Gif::elsewhere`].
    pub address: String,
    /// The video where the service of the gif has it.
    pub elsewhere: Option<String>,
    pub size: Option<(i64, i64)>,
}

/// No video of a gif is wider or higher.
const LONGEST_SIDE: i64 = 16_384;

pub fn read_gifs(embeds: &[Value]) -> Vec<Gif> {
    embeds.iter().filter_map(read_gif).collect()
}

fn read_gif(e: &Value) -> Option<Gif> {
    if e["type"].as_str() != Some("gifv") {
        return None;
    }
    let side =
        |of: &Value, name: &str| of[name].as_i64().filter(|s| (1..=LONGEST_SIDE).contains(s));
    let size = [&e["video"], &e["thumbnail"]]
        .into_iter()
        .find_map(|of| side(of, "width").zip(side(of, "height")));
    let elsewhere = text(&e["video"]["url"]);
    Some(Gif {
        link: text(&e["url"])?,
        address: text(&e["video"]["proxy_url"]).or_else(|| elsewhere.clone())?,
        elsewhere,
        size,
    })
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
