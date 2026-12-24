// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's message as a layout: texts, pictures, files and controls in the
//! order they are read, some of them inside a frame. The caps bound what one
//! message can make a client draw. See docs/discord-compat/client-commands.md.
//!
//! What an older client, search and a reader of the audit log see is [`flatten`]ed
//! from the layout by the server, so that it cannot say something else.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};

use super::{
    Button, ComponentRow, MAX_BUTTONS_PER_ROW, MAX_ROWS, Select, validate_button, validate_row,
};
use crate::hidden_chars::{draws_nothing, strip_reading_rewrites};
use crate::http::OwnPicture;

mod covers;

pub use covers::{cover, covered_files, files, pictures_mut};

/// Every piece counts, and every text, picture beside a text and control inside one.
pub const MAX_PIECES: usize = 40;
/// In all texts of a layout together.
pub const MAX_TEXT_CHARS: usize = 4000;
pub const MAX_SECTION_TEXTS: usize = 3;
pub const MAX_GALLERY_ITEMS: usize = 10;
/// Pictures of one message, over all its galleries and sections.
pub const MAX_PICTURES: usize = 40;
pub const MAX_ALT_CHARS: usize = 1024;
pub const NO_ADDRESS: &str = "a picture's url must be a plain http or https address";
const MAX_PICTURE_URL_CHARS: usize = 2048;
/// What an older client is shown of the pictures.
const MAX_FLAT_PICTURES: usize = 10;

fn yes() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Piece {
    Text {
        content: String,
    },
    /// One to three texts with a small picture or a button beside them.
    Section {
        texts: Vec<String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        thumbnail: Option<Picture>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        button: Option<Button>,
    },
    Gallery {
        items: Vec<Picture>,
    },
    /// One of the message's own files, shown here and not below the message.
    File {
        attachment_id: String,
        #[serde(default)]
        spoiler: bool,
    },
    Divider {
        #[serde(default = "yes")]
        line: bool,
        #[serde(default)]
        large: bool,
    },
    /// A frame around other pieces, never around another frame.
    Container {
        pieces: Vec<Piece>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        accent_color: Option<i64>,
        #[serde(default)]
        spoiler: bool,
    },
    Row(ComponentRow),
}

impl Piece {
    fn pictures(&self) -> &[Picture] {
        match self {
            Self::Section { thumbnail, .. } => thumbnail.as_slice(),
            Self::Gallery { items } => items,
            _ => &[],
        }
    }

    fn texts(&self) -> &[String] {
        match self {
            Self::Text { content } => std::slice::from_ref(content),
            Self::Section { texts, .. } => texts,
            _ => &[],
        }
    }
}

/// One of the message's own files, or a picture elsewhere, which a client only ever
/// loads through this server.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Picture {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub attachment_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    /// Read out by a screen reader.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default)]
    pub spoiler: bool,
}

/// What a client that knows no layouts shows instead.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Flat {
    pub text: String,
    /// Addresses of pictures elsewhere; the message's own files are shown as such.
    pub pictures: Vec<String>,
    pub rows: Vec<ComponentRow>,
}

struct Check<'a> {
    pieces: usize,
    chars: usize,
    pictures: usize,
    seen: HashSet<String>,
    files: &'a [String],
    hidden: fn(char) -> bool,
}

/// Checks a bot's layout against the caps and returns it with its texts trimmed.
/// `files` are the ids of the message's own files; the error is the wire-facing text.
pub fn validate(
    mut layout: Vec<Piece>,
    files: &[String],
    hidden: fn(char) -> bool,
) -> Result<Vec<Piece>, &'static str> {
    if layout.is_empty() {
        return Err("a layout needs at least one piece");
    }
    let mut check = Check {
        pieces: 0,
        chars: 0,
        pictures: 0,
        seen: HashSet::new(),
        files,
        hidden,
    };
    for piece in &mut layout {
        check.piece(piece, false)?;
    }
    Ok(layout)
}

impl Check<'_> {
    fn count(&mut self, more: usize) -> Result<(), &'static str> {
        self.pieces += more;
        match self.pieces > MAX_PIECES {
            true => Err("a layout holds at most 40 pieces"),
            false => Ok(()),
        }
    }

    fn piece(&mut self, piece: &mut Piece, inside: bool) -> Result<(), &'static str> {
        self.count(1)?;
        match piece {
            Piece::Text { content } => self.text(content),
            Piece::Section {
                texts,
                thumbnail,
                button,
            } => {
                if texts.is_empty() || texts.len() > MAX_SECTION_TEXTS {
                    return Err("a section needs 1 to 3 texts");
                }
                self.count(texts.len() + 1)?;
                for text in texts {
                    self.text(text)?;
                }
                match (thumbnail, button) {
                    (Some(picture), None) => self.picture(picture),
                    (None, Some(button)) => {
                        validate_button(button, self.hidden)?;
                        self.once(button.custom_id.as_ref())
                    }
                    _ => Err("a section needs a thumbnail or a button, not both"),
                }
            }
            Piece::Gallery { items } => {
                if items.is_empty() || items.len() > MAX_GALLERY_ITEMS {
                    return Err("a gallery needs 1 to 10 items");
                }
                items.iter_mut().try_for_each(|item| self.picture(item))
            }
            Piece::File { attachment_id, .. } => self.file(attachment_id),
            Piece::Divider { .. } => Ok(()),
            Piece::Container { .. } if inside => Err("a container cannot hold a container"),
            Piece::Container { pieces, .. } => {
                if pieces.is_empty() {
                    return Err("a container needs at least one piece");
                }
                pieces.iter_mut().try_for_each(|one| self.piece(one, true))
            }
            Piece::Row(row) => {
                self.count(row.buttons.len() + usize::from(row.select.is_some()))?;
                validate_row(row, &mut self.seen, self.hidden)
            }
        }
    }

    fn text(&mut self, text: &mut String) -> Result<(), &'static str> {
        *text = strip_reading_rewrites(text).trim().to_owned();
        if draws_nothing(text) {
            return Err("a text in a layout cannot be empty");
        }
        self.chars += text.chars().count();
        match self.chars > MAX_TEXT_CHARS {
            true => Err("the texts of a layout hold at most 4000 characters"),
            false => Ok(()),
        }
    }

    fn once(&mut self, custom_id: Option<&String>) -> Result<(), &'static str> {
        match custom_id.is_none_or(|id| self.seen.insert(id.clone())) {
            true => Ok(()),
            false => Err("custom_id must be unique within a message"),
        }
    }

    fn file(&self, id: &String) -> Result<(), &'static str> {
        match self.files.contains(id) {
            true => Ok(()),
            false => Err("a layout can only show files of its own message"),
        }
    }

    fn picture(&mut self, picture: &mut Picture) -> Result<(), &'static str> {
        self.pictures += 1;
        if self.pictures > MAX_PICTURES {
            return Err("a layout holds at most 40 pictures");
        }
        if let Some(text) = picture.description.take() {
            let text = strip_reading_rewrites(&text).trim().to_owned();
            if text.chars().count() > MAX_ALT_CHARS {
                return Err("a picture's description is too long");
            }
            picture.description = (!draws_nothing(&text)).then_some(text);
        }
        match (&picture.attachment_id, &picture.url) {
            (Some(id), None) => self.file(id),
            (None, Some(url)) => self.address(url),
            _ => Err("a picture needs an attachment_id or a url, not both"),
        }
    }

    fn address(&self, url: &str) -> Result<(), &'static str> {
        if OwnPicture::read(url).is_some() {
            return Ok(());
        }
        let odd = |c: char| c.is_whitespace() || (self.hidden)(c);
        let read = url::Url::parse(url).ok();
        let web = read.is_some_and(|url| matches!(url.scheme(), "http" | "https"));
        if !web || url.chars().count() > MAX_PICTURE_URL_CHARS || url.chars().any(odd) {
            return Err(NO_ADDRESS);
        }
        Ok(())
    }
}

/// The layout in reading order: its texts, its pictures, and its controls in five rows at most.
/// What is behind a spoiler stays there: a text in the marks of one, a picture or a control
/// left out.
pub fn flatten(layout: &[Piece]) -> Flat {
    let open = layout.iter().filter(|piece| !covers::is_covered(piece));
    let rows = open.flat_map(|piece| controls(std::slice::from_ref(piece)));
    let mut flat = Flat {
        rows: packed(rows.collect()),
        ..Flat::default()
    };
    let mut texts = Vec::new();
    for piece in layout {
        let covered = covers::is_covered(piece);
        for piece in in_order(std::slice::from_ref(piece)) {
            texts.extend(piece.texts().iter().map(|text| match covered {
                true => behind_marks(text),
                false => text.clone(),
            }));
            let open = piece
                .pictures()
                .iter()
                .filter(|one| !covered && !one.spoiler);
            flat.pictures.extend(open.filter_map(|one| one.url.clone()));
        }
    }
    flat.text = texts.join("\n");
    if flat.text.is_empty() && flat.rows.is_empty() {
        flat.text = covers::stand_in(layout).to_owned();
    }
    flat.pictures.truncate(MAX_FLAT_PICTURES);
    flat
}

/// The address of each picture that is not one of the message's own files.
pub fn addresses(layout: &mut [Piece]) -> impl Iterator<Item = &mut String> {
    let pictures = pictures_mut(layout).into_iter();
    pictures.filter_map(|one| one.url.as_mut())
}

/// `text` as one spoiler: on one line, because a spoiler ends with its line, and without the
/// signs that could end it early.
fn behind_marks(text: &str) -> String {
    let words: Vec<&str> = text.split_whitespace().collect();
    format!("||{}||", words.join(" ").replace(['|', '`', '\\'], ""))
}

/// Every piece except the frames, whose content stands in their place.
fn in_order(layout: &[Piece]) -> impl Iterator<Item = &Piece> {
    layout.iter().flat_map(|piece| match piece {
        Piece::Container { pieces, .. } => pieces.as_slice(),
        other => std::slice::from_ref(other),
    })
}

/// All controls a person can use, also the covered ones, a button beside a text in a row of its own.
pub fn controls(layout: &[Piece]) -> Vec<ComponentRow> {
    let rows = in_order(layout).filter_map(|piece| match piece {
        Piece::Row(row) => Some(row.clone()),
        Piece::Section {
            button: Some(button),
            ..
        } => Some(ComponentRow {
            buttons: vec![button.clone()],
            select: None,
        }),
        _ => None,
    });
    rows.collect()
}

/// Every menu, for the server to fill the ones that pick people, roles or channels.
pub fn menus_mut(layout: &mut [Piece]) -> Vec<&mut Select> {
    let mut found = Vec::new();
    for piece in layout {
        match piece {
            Piece::Row(row) => found.extend(&mut row.select),
            Piece::Container { pieces, .. } => found.extend(menus_mut(pieces)),
            _ => {}
        }
    }
    found
}

/// Joins short button rows, since an ordinary message takes only five.
fn packed(rows: Vec<ComponentRow>) -> Vec<ComponentRow> {
    if rows.len() <= MAX_ROWS {
        return rows;
    }
    let mut out: Vec<ComponentRow> = Vec::new();
    for row in rows {
        match out.last_mut() {
            Some(last)
                if last.select.is_none()
                    && row.select.is_none()
                    && last.buttons.len() + row.buttons.len() <= MAX_BUTTONS_PER_ROW =>
            {
                last.buttons.extend(row.buttons);
            }
            _ => out.push(row),
        }
    }
    out.truncate(MAX_ROWS);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn read(sent: Value) -> Result<Vec<Piece>, &'static str> {
        let layout = serde_json::from_value(sent).expect("a layout");
        validate(layout, &["f1".to_owned()], |c| c == '\u{200B}')
    }

    fn button(id: &str) -> Value {
        json!({"label": "Go", "style": "primary", "custom_id": id})
    }

    #[test]
    fn a_layout_reads_back_as_sent_and_flattens_in_reading_order() {
        let sent = json!([
            {"type": "container", "accent_color": 255, "spoiler": false, "pieces": [
                {"type": "text", "content": "# Title"},
                {"type": "section", "texts": ["body"], "button": {"label": "Go", "style": "primary",
                    "custom_id": "go", "disabled": false}},
                {"type": "divider", "line": true, "large": false},
                {"type": "gallery", "items": [
                    {"url": "https://example.org/a.png", "spoiler": false},
                    {"attachment_id": "f1", "spoiler": true}]}]},
            {"type": "text", "content": "end"},
        ]);
        let layout = read(sent.clone()).unwrap();
        assert_eq!(serde_json::to_value(&layout).unwrap(), sent);
        let flat = flatten(&layout);
        assert_eq!(flat.text, "# Title\nbody\nend");
        assert_eq!(flat.pictures, ["https://example.org/a.png"]);
        assert_eq!(flat.rows[0].buttons[0].custom_id.as_deref(), Some("go"));
    }

    #[test]
    fn what_a_spoiler_covers_stays_covered_in_the_flat_form() {
        let url = "https://example.org/a.png";
        let layout = read(json!([
            {"type": "text", "content": "Who did it?"},
            {"type": "container", "spoiler": true, "pieces": [
                {"type": "text", "content": "# The\n`butler` || no\\"},
                {"type": "gallery", "items": [{"url": url}]}]},
            {"type": "gallery", "items": [{"url": url, "spoiler": true}]},
        ]));
        let flat = flatten(&layout.unwrap());
        assert_eq!(flat.text, "Who did it?\n||# The butler  no||");
        assert!(flat.pictures.is_empty());
    }

    #[test]
    fn forty_pieces_are_the_most_wherever_they_stand() {
        let text = json!({"type": "text", "content": "x"});
        let inside = |n: usize| json!([{"type": "container", "pieces": vec![text.clone(); n]}]);
        assert!(read(inside(39)).is_ok());
        assert!(read(inside(40)).is_err());
        let row = |n: usize| json!({"type": "row", "buttons": [button(&n.to_string())]});
        let rows = |n: usize| Value::from((0..n).map(row).collect::<Vec<_>>());
        assert!(read(rows(20)).is_ok());
        assert!(read(rows(21)).is_err());
        assert_eq!(flatten(&read(rows(20)).unwrap()).rows.len(), 4);
        assert_eq!(controls(&read(rows(20)).unwrap()).len(), 20);
    }

    #[test]
    fn texts_and_pictures_are_bounded_over_the_whole_message() {
        let text = |n: usize| json!({"type": "text", "content": "x".repeat(n)});
        assert!(read(json!([text(3000), text(1000)])).is_ok());
        assert!(read(json!([text(3000), text(1001)])).is_err());
        let picture = json!({"attachment_id": "f1"});
        let gallery = json!({"type": "gallery", "items": vec![picture; 10]});
        assert!(read(Value::from(vec![gallery.clone(); 4])).is_ok());
        assert!(read(Value::from(vec![gallery; 5])).is_err());
    }

    #[test]
    fn a_piece_in_the_wrong_place_or_half_filled_is_refused() {
        let text = json!({"type": "text", "content": "x"});
        let frame = json!({"type": "container", "pieces": [text]});
        for wrong in [
            json!([]),
            json!([{"type": "container", "pieces": []}]),
            json!([{"type": "container", "pieces": [frame]}]),
            json!([{"type": "text", "content": " \u{200B}"}]),
            json!([{"type": "section", "texts": ["a"]}]),
            json!([{"type": "section", "texts": [], "button": button("a")}]),
            json!([{"type": "gallery", "items": []}]),
            json!([{"type": "gallery", "items": [{"spoiler": true}]}]),
            json!([{"type": "gallery", "items": [{"url": "javascript:alert(1)"}]}]),
            json!([{"type": "file", "attachment_id": "somebody else's"}]),
            json!([{"type": "row", "buttons": [button("a")]}, {"type": "section",
                "texts": ["a"], "button": button("a")}]),
        ] {
            assert!(read(wrong.clone()).is_err(), "{wrong}");
        }
    }
}
