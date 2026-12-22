// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stored canvas objects read into what the renderer draws, and nothing else: no database, no IO.

use std::collections::HashMap;

use serde_json::Value;

use super::palette::{self, Rgb};
use crate::canvas_edge::{EdgeEnd, edge_ends};
use crate::canvas_frame::MAX_FRAME_DEPTH;
use crate::canvas_text::{MAX_NOTE_FONT_SIZE, MIN_NOTE_FONT_SIZE};
use crate::ids::CanvasObjectId;
use crate::store::CanvasObject;

/// A box in world units.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Bx {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Bx {
    pub fn centre(self) -> (f64, f64) {
        (self.x + self.w / 2.0, self.y + self.h / 2.0)
    }
}

/// Picture bytes the SVG embeds, already a bounded preview; shared, so every object naming one holds a pointer.
#[derive(Debug, Clone)]
pub struct Picture {
    pub mime: &'static str,
    pub bytes: std::sync::Arc<[u8]>,
    /// Width times height from the header, what the rasteriser decodes for each object that draws it.
    pub pixels: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShapeKind {
    Rectangle,
    Ellipse,
    Line,
    Arrow,
}

/// What a note and a text box carry of their text.
#[derive(Debug, Clone)]
pub struct Words {
    pub text: String,
    pub size: f32,
    pub ink: Rgb,
}

#[derive(Debug, Clone)]
pub enum Kind {
    /// Points are `[x0, y0, x1, y1, ...]` relative to the box origin.
    Stroke {
        points: Vec<f32>,
        width: f32,
        colour: Rgb,
    },
    Note {
        fill: Rgb,
        opacity: f32,
        words: Option<Words>,
    },
    Text {
        words: Words,
    },
    Shape {
        shape: ShapeKind,
        flip_x: bool,
        flip_y: bool,
    },
    Image {
        picture: Option<Picture>,
        attachment: String,
    },
    /// A titled box under what it holds (decision 0145).
    Frame {
        fill: Rgb,
        opacity: f32,
        title: Option<String>,
    },
    /// A kind the renderer does not draw, as a labelled box.
    Placeholder {
        label: String,
    },
}

#[derive(Debug, Clone)]
pub struct Item {
    pub id: CanvasObjectId,
    pub bx: Bx,
    pub kind: Kind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Side {
    Auto,
    Top,
    Right,
    Bottom,
    Left,
}

#[derive(Debug, Clone, PartialEq)]
pub enum End {
    Attached(CanvasObjectId, Side),
    Free(f64, f64),
}

#[derive(Debug, Clone)]
pub struct Edge {
    pub id: CanvasObjectId,
    pub from: End,
    pub to: End,
    pub arrow: Arrow,
    pub colour: Rgb,
    pub label: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Arrow {
    None,
    End,
    Both,
}

/// Everything one render draws, in paint order.
#[derive(Debug, Default)]
pub struct Scene {
    /// Frames, outermost first, drawn before every edge and item whatever their `z_index`.
    pub frames: Vec<Item>,
    pub items: Vec<Item>,
    pub edges: Vec<Edge>,
    /// Boxes of everything an edge may attach to, in the region or not.
    pub boxes: HashMap<CanvasObjectId, Bx>,
}

/// The most points one stroke draws; a longer one is sampled down to this.
pub const MAX_STROKE_POINTS: usize = 4_000;

/// The attachments (hex sha256) the image objects among `objects` name.
pub fn image_attachments(objects: &[CanvasObject]) -> Vec<String> {
    objects
        .iter()
        .filter(|o| o.kind == "image")
        .filter_map(|o| attachment_of(&props_of(o)))
        .collect()
}

/// The ids an edge among `objects` attaches to that are not themselves among them.
pub fn missing_ends(objects: &[CanvasObject]) -> Vec<CanvasObjectId> {
    let present: std::collections::HashSet<_> = objects.iter().map(|o| o.id).collect();
    let mut missing = Vec::new();
    for object in objects.iter().filter(|o| o.kind == "edge") {
        for id in crate::canvas_edge::attached_ids(&props_of(object)) {
            if !present.contains(&id) && !missing.contains(&id) {
                missing.push(id);
            }
        }
    }
    missing
}

impl Scene {
    /// `objects` in paint order plus `ends`, the boxes of edge ends outside them; `pictures` by attachment.
    pub fn build(
        objects: &[CanvasObject],
        ends: &[CanvasObject],
        pictures: &HashMap<String, Picture>,
    ) -> Self {
        let mut scene = Self::default();
        for object in objects.iter().chain(ends) {
            scene.boxes.insert(object.id, bx_of(object));
        }
        for object in objects {
            let props = props_of(object);
            match object.kind.as_str() {
                "edge" => scene.edges.extend(edge_of(object, &props)),
                "frame" => scene.frames.push(Item {
                    id: object.id,
                    bx: bx_of(object),
                    kind: frame_of_props(&props),
                }),
                _ => scene.items.push(Item {
                    id: object.id,
                    bx: bx_of(object),
                    kind: kind_of(object, &props, pictures),
                }),
            }
        }
        scene.order_frames(objects);
        scene
    }

    /// Outer frames before the ones inside them; the sort is stable, so equal depth keeps paint order.
    fn order_frames(&mut self, objects: &[CanvasObject]) {
        let parents: HashMap<CanvasObjectId, CanvasObjectId> = objects
            .iter()
            .filter(|o| o.kind == "frame")
            .filter_map(|o| Some((o.id, frame_id_of(&props_of(o))?)))
            .collect();
        let depth = |id: CanvasObjectId| {
            let mut at = id;
            let mut depth = 0;
            while let Some(parent) = parents.get(&at).filter(|_| depth < MAX_FRAME_DEPTH) {
                at = *parent;
                depth += 1;
            }
            depth
        };
        self.frames.sort_by_cached_key(|f| depth(f.id));
    }
}

fn frame_id_of(props: &Value) -> Option<CanvasObjectId> {
    crate::canvas_frame::frame_of(props).ok().flatten()
}

fn frame_of_props(props: &Value) -> Kind {
    let fill = palette::resolve(str_of(props, "fill"), palette::TEXT_INK);
    let opacity = props
        .get("fill_opacity")
        .and_then(Value::as_f64)
        .filter(|o| o.is_finite())
        .map_or(palette::FRAME_TINT, |o| o.clamp(0.0, 1.0) as f32);
    Kind::Frame {
        fill,
        opacity,
        title: str_of(props, "title")
            .filter(|t| !t.is_empty())
            .map(str::to_owned),
    }
}

fn props_of(object: &CanvasObject) -> Value {
    serde_json::from_str(&object.props).unwrap_or(Value::Null)
}

fn bx_of(object: &CanvasObject) -> Bx {
    Bx {
        x: object.x,
        y: object.y,
        w: object.w,
        h: object.h,
    }
}

fn attachment_of(props: &Value) -> Option<String> {
    props.get("attachment")?.as_str().map(str::to_owned)
}

fn str_of<'a>(props: &'a Value, key: &str) -> Option<&'a str> {
    props.get(key)?.as_str()
}

fn kind_of(object: &CanvasObject, props: &Value, pictures: &HashMap<String, Picture>) -> Kind {
    match object.kind.as_str() {
        "stroke" => stroke_of(props),
        "note" => note_of(object, props),
        "text" => text_of(props),
        "shape" => shape_of(props),
        "image" => {
            let attachment = attachment_of(props).unwrap_or_default();
            Kind::Image {
                picture: pictures.get(&attachment).cloned(),
                attachment,
            }
        }
        "emoji" => Kind::Placeholder {
            label: "emoji".to_owned(),
        },
        "tile" => Kind::Placeholder {
            label: "module tile".to_owned(),
        },
        other => Kind::Placeholder {
            label: other.chars().take(24).collect(),
        },
    }
}

fn stroke_of(props: &Value) -> Kind {
    let flat: Vec<f32> = props
        .get("points")
        .and_then(Value::as_array)
        .map(|points| {
            points
                .iter()
                .filter_map(|p| p.as_f64().map(|f| f as f32))
                .collect()
        })
        .unwrap_or_default();
    let width = props
        .get("width")
        .and_then(Value::as_f64)
        .filter(|w| w.is_finite() && *w > 0.0)
        .map_or(3.0, |w| w.min(256.0)) as f32;
    Kind::Stroke {
        points: sample(&flat),
        width,
        colour: palette::resolve(str_of(props, "color"), palette::ANNOTATION),
    }
}

/// Every n-th point so no more than [`MAX_STROKE_POINTS`] remain, keeping the last.
fn sample(flat: &[f32]) -> Vec<f32> {
    let count = flat.len() / 2;
    if count <= MAX_STROKE_POINTS {
        return flat[..count * 2].to_vec();
    }
    let step = count.div_ceil(MAX_STROKE_POINTS);
    let mut out: Vec<f32> = (0..count)
        .step_by(step)
        .flat_map(|i| [flat[2 * i], flat[2 * i + 1]])
        .collect();
    out.extend_from_slice(&flat[2 * (count - 1)..2 * count]);
    out
}

/// A text step's font size in world units, by the wire key.
fn step_size(key: Option<&str>) -> f32 {
    match key {
        Some("small") => 14.0,
        Some("large") => 24.0,
        _ => 20.0,
    }
}

fn note_of(object: &CanvasObject, props: &Value) -> Kind {
    let fill = palette::resolve(str_of(props, "fill"), palette::NOTE);
    let opacity = props
        .get("fill_opacity")
        .and_then(Value::as_f64)
        .filter(|o| o.is_finite())
        .map_or(palette::NOTE_TINT, |o| o.clamp(0.0, 1.0) as f32);
    let base = props
        .get("font_size")
        .and_then(Value::as_f64)
        .filter(|f| f.is_finite())
        .map_or_else(
            || (object.w * 18.0 / 330.0).min(object.h * 18.0 / 210.0),
            |f| f.clamp(MIN_NOTE_FONT_SIZE, MAX_NOTE_FONT_SIZE),
        ) as f32;
    let size = base * step_size(str_of(props, "size")) / 20.0;
    let words = str_of(props, "text")
        .filter(|t| !t.is_empty())
        .map(|text| Words {
            text: text.to_owned(),
            size,
            ink: palette::note_ink(str_of(props, "color"), fill, opacity),
        });
    Kind::Note {
        fill,
        opacity,
        words,
    }
}

fn text_of(props: &Value) -> Kind {
    let ink = match str_of(props, "color") {
        None | Some("ink") => palette::TEXT_INK,
        key => palette::resolve(key, palette::ANNOTATION),
    };
    Kind::Text {
        words: Words {
            text: str_of(props, "text").unwrap_or_default().to_owned(),
            size: step_size(str_of(props, "size")),
            ink,
        },
    }
}

fn shape_of(props: &Value) -> Kind {
    let shape = match str_of(props, "shape") {
        Some("ellipse") => ShapeKind::Ellipse,
        Some("line") => ShapeKind::Line,
        Some("arrow") => ShapeKind::Arrow,
        _ => ShapeKind::Rectangle,
    };
    Kind::Shape {
        shape,
        flip_x: props.get("flip_x").and_then(Value::as_bool) == Some(true),
        flip_y: props.get("flip_y").and_then(Value::as_bool) == Some(true),
    }
}

fn side_of(end: Option<&Value>) -> Side {
    match end.and_then(|e| e.get("side")).and_then(Value::as_str) {
        Some("top") => Side::Top,
        Some("right") => Side::Right,
        Some("bottom") => Side::Bottom,
        Some("left") => Side::Left,
        _ => Side::Auto,
    }
}

fn end_of(end: EdgeEnd, raw: Option<&Value>) -> End {
    match end {
        EdgeEnd::Attached(id) => End::Attached(id, side_of(raw)),
        EdgeEnd::Free { x, y } => End::Free(x, y),
    }
}

fn edge_of(object: &CanvasObject, props: &Value) -> Option<Edge> {
    let (from, to) = edge_ends(props).ok()?;
    let arrow = match str_of(props, "arrow") {
        Some("none") => Arrow::None,
        Some("both") => Arrow::Both,
        _ => Arrow::End,
    };
    Some(Edge {
        id: object.id,
        from: end_of(from, props.get("from")),
        to: end_of(to, props.get("to")),
        arrow,
        colour: palette::resolve(str_of(props, "color"), palette::EDGE_INK),
        label: str_of(props, "label")
            .filter(|l| !l.is_empty())
            .map(str::to_owned),
    })
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use super::*;
    use crate::ids::Seq;

    fn object(kind: &str, props: &str) -> CanvasObject {
        CanvasObject {
            id: CanvasObjectId::generate(),
            kind: kind.to_owned(),
            z_index: 1,
            x: 0.0,
            y: 0.0,
            w: 10.0,
            h: 10.0,
            props: props.to_owned(),
            author_id: None,
            seq: Seq(1),
            created_at: 0,
        }
    }

    #[test]
    fn objects_naming_one_picture_share_its_bytes() {
        let hash = "ab".repeat(32);
        let props = format!(r#"{{"attachment":"{hash}"}}"#);
        let objects: Vec<_> = (0..5_000).map(|_| object("image", &props)).collect();
        let bytes: Arc<[u8]> = vec![1; 1_000_000].into();
        let picture = Picture {
            mime: "image/png",
            bytes: Arc::clone(&bytes),
            pixels: 1,
        };
        let pictures = HashMap::from([(hash, picture)]);

        let scene = Scene::build(&objects, &[], &pictures);

        assert_eq!(scene.items.len(), 5_000);
        assert_eq!(Arc::strong_count(&bytes), 5_002);
    }

    #[test]
    fn an_outer_frame_comes_before_the_frame_inside_it() {
        let outer = object("frame", "{}");
        let inner = object("frame", &format!(r#"{{"frame_id":"{}"}}"#, outer.id));
        let objects = [inner.clone(), outer.clone()];

        let scene = Scene::build(&objects, &[], &HashMap::new());

        let order: Vec<_> = scene.frames.iter().map(|f| f.id).collect();
        assert_eq!(order, [outer.id, inner.id]);
    }
}
