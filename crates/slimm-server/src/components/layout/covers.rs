// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a layout hides, and what is said where all of it is hidden or a picture.

use super::{Picture, Piece, in_order};
use crate::arrange::Arrange as _;

pub(super) fn is_covered(piece: &Piece) -> bool {
    matches!(piece, Piece::Container { spoiler: true, .. })
}

/// The message's own files that have their place in the layout.
pub fn files(layout: &[Piece]) -> Vec<&str> {
    placements(layout).into_iter().map(|(id, _)| id).collect()
}

/// Those of them that are hidden wherever they are shown.
pub fn covered_files(layout: &[Piece]) -> Vec<String> {
    let placements = placements(layout);
    let shown = |id: &str| placements.iter().any(|(one, hidden)| *one == id && !hidden);
    let mut covered: Vec<String> = placements
        .iter()
        .filter(|(id, _)| !shown(id))
        .map(|(id, _)| (*id).to_owned())
        .collect();
    covered.arrange();
    covered.dedup();
    covered
}

/// Hides each of `files` wherever `layout` shows it.
pub fn cover(layout: &mut [Piece], files: &[String]) {
    let is_hidden = |id: Option<&String>| id.is_some_and(|id| files.contains(id));
    for piece in layout {
        match piece {
            Piece::File {
                attachment_id,
                spoiler,
            } => *spoiler |= is_hidden(Some(attachment_id)),
            Piece::Container { pieces, .. } => cover(pieces, files),
            other => {
                for one in pictures_mut(std::slice::from_mut(other)) {
                    one.spoiler |= is_hidden(one.attachment_id.as_ref());
                }
            }
        }
    }
}

/// Every picture of the layout, those in containers too.
pub fn pictures_mut(layout: &mut [Piece]) -> Vec<&mut Picture> {
    let mut found = Vec::new();
    for piece in layout {
        match piece {
            Piece::Section { thumbnail, .. } => found.extend(thumbnail),
            Piece::Gallery { items } => found.extend(items),
            Piece::Container { pieces, .. } => found.extend(pictures_mut(pieces)),
            Piece::Text { .. } | Piece::File { .. } | Piece::Divider { .. } | Piece::Row(_) => {}
        }
    }
    found
}

/// Every place of an own file, and whether it is hidden there.
fn placements(layout: &[Piece]) -> Vec<(&str, bool)> {
    let mut found = Vec::new();
    for outer in layout {
        let covered = is_covered(outer);
        for piece in in_order(std::slice::from_ref(outer)) {
            if let Piece::File {
                attachment_id,
                spoiler,
            } = piece
            {
                found.push((attachment_id.as_str(), covered || *spoiler));
            }
            for one in piece.pictures() {
                let place = |id| (id, covered || one.spoiler);
                found.extend(one.attachment_id.as_deref().map(place));
            }
        }
    }
    found
}

/// For a layout without a word in it: an older app, a notification and search would otherwise
/// have an empty message. A file or a control says enough by itself.
pub(super) fn stand_in(layout: &[Piece]) -> &'static str {
    if !files(layout).is_empty() {
        return "";
    }
    let mut pictures = 0;
    for outer in layout {
        for one in in_order(std::slice::from_ref(outer)).flat_map(Piece::pictures) {
            if !is_covered(outer) && !one.spoiler {
                return "Picture";
            }
            pictures += 1;
        }
    }
    match pictures {
        0 => "Message without text",
        _ => "Hidden picture",
    }
}

#[cfg(test)]
mod tests {
    use super::super::flatten;
    use super::*;
    use serde_json::{Value, json};

    fn read(sent: Value) -> Vec<Piece> {
        serde_json::from_value(sent).expect("a layout")
    }

    #[test]
    fn a_file_is_covered_only_where_no_place_shows_it() {
        let layout = read(json!([
            {"type": "file", "attachment_id": "a", "spoiler": true},
            {"type": "gallery", "items": [{"attachment_id": "b", "spoiler": true},
                {"attachment_id": "c"}]},
            {"type": "container", "spoiler": true, "pieces": [
                {"type": "file", "attachment_id": "b"},
                {"type": "file", "attachment_id": "c"},
                {"type": "section", "texts": ["x"], "thumbnail": {"attachment_id": "d"}}]},
        ]));
        assert_eq!(covered_files(&layout), ["a", "b", "d"]);
        assert_eq!(files(&layout), ["a", "b", "c", "b", "c", "d"]);
    }

    #[test]
    fn a_file_that_is_a_spoiler_is_one_at_every_place() {
        let mut layout = read(json!([
            {"type": "file", "attachment_id": "a"},
            {"type": "container", "pieces": [
                {"type": "gallery", "items": [{"attachment_id": "a"}, {"attachment_id": "b"}]},
                {"type": "section", "texts": ["x"], "thumbnail": {"attachment_id": "a"}}]},
        ]));
        cover(&mut layout, &["a".to_owned()]);
        assert_eq!(covered_files(&layout), ["a"]);
    }

    #[test]
    fn a_layout_without_a_word_is_never_an_empty_message() {
        let picture = |hidden| json!({"url": "https://example.org/a.png", "spoiler": hidden});
        let gallery = |hidden| json!({"type": "gallery", "items": [picture(hidden)]});
        let said = |sent| flatten(&read(sent)).text;
        assert_eq!(said(json!([gallery(false)])), "Picture");
        assert_eq!(said(json!([gallery(true)])), "Hidden picture");
        let frame = json!({"type": "container", "spoiler": true, "pieces": [gallery(false)]});
        assert_eq!(said(json!([frame])), "Hidden picture");
        assert_eq!(said(json!([{"type": "divider"}])), "Message without text");
        let row = json!({"type": "row", "buttons": [
            {"label": "Go", "style": "primary", "custom_id": "go"}]});
        assert_eq!(said(json!([row])), "", "a button is something to see");
        let hidden = json!({"type": "container", "spoiler": true, "pieces": [row]});
        assert_eq!(said(json!([hidden])), "Message without text");
        assert_eq!(said(json!([{"type": "file", "attachment_id": "a"}])), "");
    }
}
