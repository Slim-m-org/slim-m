// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a `frame` canvas object may carry in its props, and the membership key any object may
//! carry (decision 0145).

use serde_json::Value;

use crate::canvas_text::is_colour;
use crate::hidden_chars::is_hidden_char;
use crate::ids::CanvasObjectId;

/// Longest frame title, in characters.
pub const MAX_TITLE_CHARS: usize = 120;

/// Frames nested in each other, outermost included, so one move walks a bounded tree.
pub const MAX_FRAME_DEPTH: usize = 8;

/// Objects one frame may hold, nested ones included: one `ops/batch` carries 200 ops, and moving a
/// frame into another is its own move and its own `edit` plus one move per object below it.
pub const MAX_FRAME_SUBTREE: usize = 198;

/// The props key that names the frame an object sits in; absent or `null` means none.
pub const FRAME_KEY: &str = "frame_id";

/// The frame an object's props name, or an error when the key is not a UUID string.
///
/// `null` and an absent key both mean the object sits in no frame.
pub fn frame_of(props: &Value) -> Result<Option<CanvasObjectId>, &'static str> {
    match props.get(FRAME_KEY) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(raw)) => uuid::Uuid::parse_str(raw)
            .map(|id| Some(CanvasObjectId(id)))
            .map_err(|_| "props.frame_id must be a frame's id"),
        Some(_) => Err("props.frame_id must be a frame's id"),
    }
}

/// Refuses frame props a client could not have produced: a title that is not a single plain line,
/// or a fill that is not a colour; every other key passes.
pub fn check_frame_props(props: &Value) -> Result<(), &'static str> {
    let known = |key: &str| props.get(key).filter(|v| !v.is_null());
    if let Some(title) = known("title") {
        let Some(title) = title.as_str() else {
            return Err("props.title must be a string");
        };
        if title.chars().count() > MAX_TITLE_CHARS {
            return Err("props.title is too long");
        }
        if title.chars().any(is_hidden_char) {
            return Err("props.title holds hidden characters");
        }
    }
    if known("fill").is_some_and(|v| !v.as_str().is_some_and(is_colour)) {
        return Err("a frame fill is a colour key or #rrggbb");
    }
    if known("fill_opacity").is_some_and(|v| {
        !v.as_f64()
            .is_some_and(|n| n.is_finite() && (0.0..=1.0).contains(&n))
    }) {
        return Err("props.fill_opacity must be a number from 0 to 1");
    }
    frame_of(props).map(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_frame_id_is_a_uuid_or_absent() {
        let id = uuid::Uuid::now_v7().to_string();
        assert!(matches!(frame_of(&json!({ "frame_id": id })), Ok(Some(_))));
        assert_eq!(frame_of(&json!({})), Ok(None));
        assert_eq!(frame_of(&json!({ "frame_id": null })), Ok(None));
        assert!(frame_of(&json!({ "frame_id": "nope" })).is_err());
        assert!(frame_of(&json!({ "frame_id": 7 })).is_err());
    }

    #[test]
    fn a_title_is_one_short_plain_line() {
        assert!(check_frame_props(&json!({ "title": "Doing" })).is_ok());
        assert!(check_frame_props(&json!({ "title": "x".repeat(121) })).is_err());
        assert!(check_frame_props(&json!({ "title": "a\u{202E}b" })).is_err());
        assert!(check_frame_props(&json!({ "title": "a\nb" })).is_err());
        assert!(check_frame_props(&json!({ "title": 3 })).is_err());
    }

    #[test]
    fn a_fill_is_a_colour_and_an_opacity_a_fraction() {
        assert!(check_frame_props(&json!({ "fill": "#aabbcc", "fill_opacity": 0.5 })).is_ok());
        assert!(check_frame_props(&json!({ "fill": "no spaces" })).is_err());
        assert!(check_frame_props(&json!({ "fill_opacity": 2 })).is_err());
    }
}
