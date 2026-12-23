// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages laid out with the newer components, made into the native layout.

use std::collections::HashSet;

use serde_json::{Map, Value};
use slimm_discord::component::{
    ACTION_ROW, BUTTON, CONTAINER, Component, FILE, MEDIA_GALLERY, SECTION, SEPARATOR,
    TEXT_DISPLAY, THUMBNAIL,
};
use slimm_discord::error::FieldErrors;
use slimm_discord::text::{AllowedMentions, NativeNames, to_native, with_standard_emoji};

use super::components::{Emoji, button, check_control, to_rows};
use super::files::{OwnFile, OwnFiles};
use crate::components::layout::{
    self, MAX_ALT_CHARS, MAX_GALLERY_ITEMS, MAX_PIECES, MAX_SECTION_TEXTS, MAX_TEXT_CHARS, Picture,
    Piece,
};
use crate::discord::extras::Extras;
use crate::discord::fault::Answer;
use crate::hidden_chars::{draws_nothing, strip_reading_rewrites};
use crate::http::hidden_chars::is_hidden_char;

const LARGE: u64 = 2;

struct Check<'a> {
    seen: HashSet<&'a str>,
    wrong: &'a mut FieldErrors,
}

pub(super) fn check(components: &[Component], wrong: &mut FieldErrors) {
    let (mut count, mut text) = (0, 0);
    for component in components {
        component.walk(&mut |one| {
            count += 1;
            let content = one.content.as_deref().unwrap_or("");
            text += content.chars().count();
        });
    }
    if count > MAX_PIECES {
        let said = "The total number of components may not exceed 40.";
        return wrong.add("components", "BASE_TYPE_MAX_LENGTH", said);
    }
    if text > MAX_TEXT_CHARS {
        let said = "The total text of all components may not exceed 4000 characters.";
        // An answer names either the list or its members, never both at once.
        return wrong.add("components", "BASE_TYPE_MAX_LENGTH", said);
    }
    let seen = HashSet::new();
    let mut check = Check { seen, wrong };
    for (index, component) in components.iter().enumerate() {
        check.piece(component, &format!("components.{index}"), false);
    }
}

impl<'a> Check<'a> {
    fn count(&mut self, at: &str, count: usize, most: usize) {
        if !(1..=most).contains(&count) {
            let said = format!("Must be between 1 and {most} in length.");
            self.wrong.add(at, "BASE_TYPE_BAD_LENGTH", said);
        }
    }

    fn control(&mut self, one: &'a Component, at: &str) {
        check_control(one, at, self.wrong);
        if let Some(id) = &one.custom_id
            && !self.seen.insert(id)
        {
            let said = "Component custom id cannot be duplicated";
            let at = format!("{at}.custom_id");
            self.wrong.add(&at, "COMPONENT_CUSTOM_ID_DUPLICATED", said);
        }
    }

    fn piece(&mut self, one: &'a Component, at: &str, inside: bool) {
        let children = format!("{at}.components");
        match one.kind {
            TEXT_DISPLAY => {
                let content = one.content.as_deref().unwrap_or("");
                self.wrong
                    .length(&format!("{at}.content"), content, 1, MAX_TEXT_CHARS);
            }
            ACTION_ROW => {
                self.count(&children, one.components.len(), 5);
                for (number, control) in one.components.iter().enumerate() {
                    self.control(control, &format!("{children}.{number}"));
                }
            }
            SECTION => {
                self.count(&children, one.components.len(), MAX_SECTION_TEXTS);
                for (number, text) in one.components.iter().enumerate() {
                    let at = format!("{children}.{number}");
                    match text.kind {
                        TEXT_DISPLAY => self.piece(text, &at, true),
                        _ => self.wrong_kind(&at, "(10,)"),
                    }
                }
                let at = format!("{at}.accessory");
                match one.accessory.as_deref() {
                    None => self.wrong.required(&at),
                    Some(beside) if beside.kind == BUTTON => self.control(beside, &at),
                    Some(beside) if beside.kind == THUMBNAIL => {}
                    Some(_) => self.wrong_kind(&at, "(2, 11)"),
                }
            }
            MEDIA_GALLERY => {
                let count = items(one).len();
                self.count(&format!("{at}.items"), count, MAX_GALLERY_ITEMS);
            }
            CONTAINER if !inside => {
                self.count(&children, one.components.len(), MAX_PIECES);
                for (number, piece) in one.components.iter().enumerate() {
                    self.piece(piece, &format!("{children}.{number}"), true);
                }
            }
            CONTAINER | BUTTON | THUMBNAIL => self.wrong_kind(at, "(1, 9, 10, 12, 13, 14, 17)"),
            // A kind newer than this server is left out and still reads back.
            _ => {}
        }
    }

    fn wrong_kind(&mut self, at: &str, known: &str) {
        let said = format!("Value of field \"type\" must be one of {known}.");
        self.wrong.add(at, "UNION_TYPE_CHOICES", said);
    }
}

fn items(gallery: &Component) -> &[Value] {
    let items = gallery.extra.get("items").and_then(Value::as_array);
    items.map_or(&[], Vec::as_slice)
}

/// Every text of a layout that may name somebody.
pub(super) fn texts(components: &[Component]) -> Vec<&str> {
    let mut found = Vec::new();
    for component in components {
        component.walk(&mut |one| found.extend(one.content.as_deref()));
    }
    found
}

/// What the pieces are made with.
pub(super) struct Maker<'a> {
    pub(super) names: &'a NativeNames,
    pub(super) allowed: Option<&'a AllowedMentions>,
    pub(super) files: &'a OwnFiles,
    pub(super) emoji: &'a Emoji,
}

impl Maker<'_> {
    /// `sent` as native pieces. Its addresses of own files are changed to `attachment://`,
    /// since the links a bot reads run out.
    pub(super) fn layout(&self, sent: &mut [Component], extras: &mut Extras) -> Answer<Vec<Piece>> {
        let mut wrong = FieldErrors::default();
        let mut pieces = Vec::new();
        for (index, one) in sent.iter_mut().enumerate() {
            let at = format!("components.{index}");
            if one.kind != CONTAINER {
                pieces.extend(self.piece(one, &at, (extras, &mut wrong)));
                continue;
            }
            let mut inside = Vec::new();
            for (number, child) in one.components.iter_mut().enumerate() {
                let at = format!("{at}.components.{number}");
                inside.extend(self.piece(child, &at, (extras, &mut wrong)));
            }
            if !inside.is_empty() {
                pieces.push(Piece::Container {
                    pieces: inside,
                    accent_color: one.extra.get("accent_color").and_then(Value::as_i64),
                    spoiler: is_set(&one.extra, "spoiler"),
                });
            }
        }
        wrong.done()?;
        let checked = layout::validate(pieces, &self.files.ids(), is_hidden_char);
        checked.map_err(|said| FieldErrors::one("components", "BASE_TYPE_BAD_VALUE", said).into())
    }

    fn piece(
        &self,
        one: &mut Component,
        at: &str,
        (extras, wrong): (&mut Extras, &mut FieldErrors),
    ) -> Option<Piece> {
        match one.kind {
            // Bots put an invisible character for a gap.
            TEXT_DISPLAY => Some(match self.text(one) {
                Some(content) => Piece::Text { content },
                None => Piece::Divider {
                    line: false,
                    large: false,
                },
            }),
            SECTION => self.section(one, at, (extras, wrong)),
            MEDIA_GALLERY => {
                let items = one.extra.get_mut("items").and_then(Value::as_array_mut);
                let mut pictures = Vec::new();
                for (number, item) in items.into_iter().flatten().enumerate() {
                    let at = format!("{at}.items.{number}");
                    pictures.extend(self.picture(item.as_object_mut(), &at, wrong));
                }
                Some(Piece::Gallery { items: pictures })
            }
            FILE => {
                let spoiler = is_set(&one.extra, "spoiler");
                let file = self.own(one.extra.get_mut("file"), &format!("{at}.file"), wrong);
                file.map(|file| Piece::File {
                    attachment_id: file.hash.clone(),
                    spoiler: spoiler || file.is_spoiler(),
                })
            }
            SEPARATOR => Some(Piece::Divider {
                line: one.extra.get("divider") != Some(&Value::Bool(false)),
                large: one.extra.get("spacing").and_then(Value::as_u64) == Some(LARGE),
            }),
            ACTION_ROW => {
                let rows = to_rows(std::slice::from_ref(one), (self.emoji, extras));
                rows.into_iter().next().map(Piece::Row)
            }
            _ => None,
        }
    }

    fn text(&self, one: &Component) -> Option<String> {
        let sent = one.content.as_deref().unwrap_or("");
        let native = with_standard_emoji(&to_native(sent, self.names, self.allowed));
        let native = strip_reading_rewrites(&native).trim().to_owned();
        (!draws_nothing(&native)).then_some(native)
    }

    fn section(
        &self,
        one: &mut Component,
        at: &str,
        (extras, wrong): (&mut Extras, &mut FieldErrors),
    ) -> Option<Piece> {
        let texts: Vec<String> = one.components.iter().filter_map(|t| self.text(t)).collect();
        let beside = one.accessory.as_deref_mut()?;
        let (mut thumbnail, mut shown) = (None, None);
        match beside.kind {
            BUTTON => shown = Some(button(beside, self.emoji, extras)),
            _ => {
                let at = format!("{at}.accessory");
                thumbnail = self.picture(Some(&mut beside.extra), &at, wrong);
            }
        }
        if !texts.is_empty() {
            return Some(Piece::Section {
                texts,
                thumbnail,
                button: shown,
            });
        }
        let alone = thumbnail.map(|one| Piece::Gallery { items: vec![one] });
        alone.or_else(|| {
            Some(Piece::Row(crate::components::ComponentRow {
                buttons: vec![shown?],
                select: None,
            }))
        })
    }

    fn picture(
        &self,
        item: Option<&mut Map<String, Value>>,
        at: &str,
        wrong: &mut FieldErrors,
    ) -> Option<Picture> {
        let at = format!("{at}.media");
        let Some(item) = item else {
            wrong.required(&at);
            return None;
        };
        let description = item.get("description").and_then(Value::as_str);
        let description = description.map(str::to_owned);
        if let Some(text) = &description {
            wrong.length(&format!("{at}.description"), text, 0, MAX_ALT_CHARS);
        }
        let spoiler = is_set(item, "spoiler");
        let address = item.get("media").and_then(address);
        let elsewhere = address
            .filter(|url| url.starts_with("http") && self.files.find(url).is_none())
            .map(str::to_owned);
        let file = match elsewhere {
            Some(_) => None,
            None => Some(self.own(item.get_mut("media"), &at, wrong)?),
        };
        Some(Picture {
            attachment_id: file.map(|file| file.hash.clone()),
            url: elsewhere,
            description,
            spoiler: spoiler || file.is_some_and(OwnFile::is_spoiler),
        })
    }

    /// The message's own file that `media` names, which is then named by its name.
    fn own(
        &self,
        media: Option<&mut Value>,
        at: &str,
        wrong: &mut FieldErrors,
    ) -> Option<&OwnFile> {
        let at = format!("{at}.url");
        let Some(media) = media else {
            wrong.required(&at);
            return None;
        };
        let Some(url) = address(media) else {
            wrong.required(&at);
            return None;
        };
        let Some(file) = self.files.find(url) else {
            let code = "UNFURLED_MEDIA_ITEM_REFERENCED_ATTACHMENT_NOT_FOUND";
            let said = format!("The referenced attachment (\"{url}\") was not found");
            wrong.add(&at, code, said);
            return None;
        };
        *media = serde_json::json!({"url": format!("attachment://{}", file.name)});
        Some(file)
    }
}

fn address(media: &Value) -> Option<&str> {
    media.get("url").and_then(Value::as_str)
}

fn is_set(fields: &Map<String, Value>, name: &str) -> bool {
    fields.get(name) == Some(&Value::Bool(true))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// The places of what is wrong, joined with dots, and their codes.
    fn refused(sent: Value) -> String {
        let mut wrong = FieldErrors::default();
        check(
            &serde_json::from_value::<Vec<Component>>(sent).unwrap(),
            &mut wrong,
        );
        serde_json::to_string(&wrong.into_body()).unwrap()
    }

    #[test]
    fn a_whole_panel_is_fine() {
        let sent = json!([{"type": 17, "accent_color": 5, "components": [
            {"type": 10, "content": "# Title"},
            {"type": 9, "components": [{"type": 10, "content": "body"}],
             "accessory": {"type": 2, "style": 1, "custom_id": "go", "label": "Go"}},
            {"type": 14}, {"type": 99, "anything": true},
            {"type": 12, "items": [{"media": {"url": "https://example.org/a.png"}}]},
        ]}]);
        assert!(!refused(sent).contains("_errors"));
    }

    #[test]
    fn what_stands_beside_a_section_is_checked_like_any_control() {
        let button = json!({"type": 2, "style": 1, "custom_id": "go", "label": "Go"});
        let section = json!({"type": 9, "components": [{"type": 10, "content": "a"}],
            "accessory": button});
        assert!(refused(json!([section, section])).contains("COMPONENT_CUSTOM_ID_DUPLICATED"));
        let bare = json!({"type": 9, "components": [{"type": 10, "content": "a"}]});
        assert!(refused(json!([bare])).contains("BASE_TYPE_REQUIRED"));
        assert!(refused(json!(vec![section; 14])).contains("may not exceed 40"));
    }

    #[test]
    fn a_piece_in_the_wrong_place_is_refused_there() {
        let text = json!({"type": 10, "content": "x"});
        let frame = json!({"type": 17, "components": [text]});
        for wrong in [
            json!([{"type": 17, "components": [frame]}]),
            json!([{"type": 2, "style": 1, "custom_id": "a", "label": "a"}]),
            json!([{"type": 12, "items": []}]),
            json!([{"type": 10, "content": ""}]),
            json!([{"type": 10, "content": "x".repeat(4001)}]),
        ] {
            assert!(refused(wrong.clone()).contains("_errors"), "{wrong}");
        }
    }
}
