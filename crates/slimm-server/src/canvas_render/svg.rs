// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A [`Scene`] written as SVG in world units, text as one `<text>` per laid-out line.

use std::fmt::Write as _;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;

use super::budget::{Cancel, Cancelled, MAX_SVG_BYTES, Work};
use super::palette::{self, Rgb};
use super::route::{self, Pt};
use super::scene::{Bx, Edge, End, Item, Kind, Scene, ShapeKind};
use crate::store::{BOARD_MAX_X, BOARD_MAX_Y, BOARD_MIN_X, BOARD_MIN_Y};

/// The region drawn and how many output pixels one world unit is.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct View {
    pub min_x: f64,
    pub min_y: f64,
    pub w: f64,
    pub h: f64,
    pub scale: f64,
}

impl View {
    pub fn max_y(&self) -> f64 {
        self.min_y + self.h
    }

    /// The output size in pixels.
    pub fn pixels(&self) -> (u32, u32) {
        let px = |len: f64| (len * self.scale).round().max(1.0) as u32;
        (px(self.w), px(self.h))
    }
}

pub(super) const MIN_INK_PX: f64 = 1.5;
const EDGE_LINE: f64 = 2.5;
const SHAPE_OUTLINE: f64 = 2.0;
/// Outlines and strokes cost the rasteriser about this many fill pixels per pixel of ink.
const INK_WEIGHT: f64 = 20.0;
/// A resampled picture costs about this many fill pixels per pixel it covers.
const PICTURE_WEIGHT: f64 = 16.0;

pub(super) fn n(value: f64) -> String {
    let mut s = format!("{value:.2}");
    if s.contains('.') {
        s.truncate(s.trim_end_matches('0').trim_end_matches('.').len());
    }
    if s == "-0" { "0".to_owned() } else { s }
}

/// The two characters XML 1.0 forbids that are not controls.
fn is_not_xml(c: char) -> bool {
    matches!(c, '\u{FFFE}' | '\u{FFFF}')
}

pub(super) fn escape(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for c in raw.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\t' | '\n' | '\r' => out.push(' '),
            c if c.is_control() || is_not_xml(c) => {}
            c => out.push(c),
        }
    }
    out
}

/// A finished document, and whether anything was left out for want of budget.
pub struct Written {
    pub svg: String,
    pub truncated: bool,
}

/// What every drawing step writes into and spends from.
pub(super) struct Writer {
    pub(super) out: String,
    pub(super) view: View,
    pub(super) work: Work,
}

impl Writer {
    fn overlaps(&self, b: Bx) -> bool {
        b.x <= self.view.min_x + self.view.w
            && b.x + b.w >= self.view.min_x
            && b.y <= self.view.max_y()
            && b.y + b.h >= self.view.min_y
    }

    /// Pool cost of `length` world units of line `width` wide, capped at the whole view.
    fn ink(&self, length: f64, width: f64) -> f64 {
        let v = &self.view;
        let view_area = v.w * v.h * v.scale * v.scale;
        let ink = length * width.max(MIN_INK_PX / v.scale) * v.scale * v.scale;
        ink.min(view_area) * INK_WEIGHT
    }

    /// The pool cost of the item inside the region: weighted ink for strokes and outlines, the box for fills, plus a weighted picture.
    fn pixels_of(&self, item: &Item) -> u64 {
        let (b, v) = (item.bx, &self.view);
        let across = (b.x + b.w).min(v.min_x + v.w) - b.x.max(v.min_x);
        let down = (b.y + b.h).min(v.max_y()) - b.y.max(v.min_y);
        let area = across.max(0.0) * down.max(0.0) * v.scale * v.scale;
        let cost = match &item.kind {
            Kind::Stroke { points, width, .. } => {
                let width = f64::from(*width);
                let joins = (width * v.scale).powi(2).min(v.w * v.h * v.scale * v.scale);
                let segments: f64 = points
                    .windows(4)
                    .step_by(2)
                    .map(|w| {
                        self.ink(f64::from(w[2] - w[0]).hypot(f64::from(w[3] - w[1])), width)
                            + joins
                    })
                    .sum();
                segments.max(1.0)
            }
            Kind::Shape { .. } => area.min(self.ink(2.0 * (b.w + b.h), SHAPE_OUTLINE)),
            Kind::Image {
                picture: Some(pic), ..
            } => area * PICTURE_WEIGHT + pic.pixels as f64,
            _ => area,
        };
        cost.ceil() as u64
    }

    /// Draws an item that overlaps the region while the pixel pool lasts; past it the item is left out.
    fn paint(&mut self, item: &Item) {
        if !self.overlaps(item.bx) {
            return;
        }
        let cost = self.pixels_of(item);
        if self.work.take_pixels(cost) {
            self.item(item);
        }
    }

    fn has_room(&mut self) -> bool {
        let room = self.out.len() < MAX_SVG_BYTES;
        self.work.truncated |= !room;
        room
    }
}

/// The whole board as an SVG document, stopping with [`Cancelled`] the moment `cancel` says so.
///
/// Objects outside the region are skipped, and spending past the work budget or the byte cap leaves
/// the rest out and sets `truncated`.
pub fn write(scene: &Scene, view: &View, cancel: &Cancel) -> Result<Written, Cancelled> {
    let (pw, ph) = view.pixels();
    let mut w = Writer {
        out: String::with_capacity(16 * 1024),
        view: *view,
        work: Work::default(),
    };
    let _ = write!(
        w.out,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{pw}" height="{ph}" viewBox="{} {} {} {}">"#,
        n(view.min_x),
        n(view.min_y),
        n(view.w),
        n(view.h),
    );
    let _ = write!(
        w.out,
        r#"<rect x="{}" y="{}" width="{}" height="{}" fill="{}"/>"#,
        n(view.min_x),
        n(view.min_y),
        n(view.w),
        n(view.h),
        palette::BACKGROUND.hex(),
    );
    w.board_frame();
    for frame in &scene.frames {
        cancel.check()?;
        if !w.has_room() {
            break;
        }
        w.paint(frame);
    }
    for edge in &scene.edges {
        cancel.check()?;
        if !w.has_room() {
            break;
        }
        w.edge(scene, edge);
    }
    for item in &scene.items {
        cancel.check()?;
        if !w.has_room() {
            break;
        }
        w.paint(item);
    }
    w.out.push_str("</svg>");
    Ok(Written {
        svg: w.out,
        truncated: w.work.truncated,
    })
}

impl Writer {
    fn board_frame(&mut self) {
        let _ = write!(
            self.out,
            r#"<rect x="{}" y="{}" width="{}" height="{}" fill="none" stroke="{}" stroke-width="{}"/>"#,
            n(BOARD_MIN_X),
            n(BOARD_MIN_Y),
            n(BOARD_MAX_X - BOARD_MIN_X),
            n(BOARD_MAX_Y - BOARD_MIN_Y),
            palette::BOARD_FRAME.hex(),
            n(MIN_INK_PX / self.view.scale),
        );
    }

    fn edge(&mut self, scene: &Scene, edge: &Edge) {
        let box_of = |end: &End| match end {
            End::Attached(id, _) => scene.boxes.get(id).copied(),
            End::Free(..) => None,
        };
        let Some(route) = route::route(&edge.from, &edge.to, box_of(&edge.from), box_of(&edge.to))
        else {
            return;
        };
        let bounds = route.bounds();
        if !self.overlaps(bounds) {
            return;
        }
        let length = (bounds.w + bounds.h).max(1.0);
        if !self
            .work
            .take_pixels(self.ink(length, EDGE_LINE).ceil() as u64)
        {
            return;
        }
        let colour = edge.colour.hex();
        let p = |pt: Pt| format!("{} {}", n(pt.0), n(pt.1));
        let _ = write!(
            self.out,
            r#"<g data-id="{}" data-kind="edge"><path d="M {} C {} {} {}" fill="none" stroke="{colour}" stroke-width="{}" stroke-linecap="round"/>"#,
            edge.id,
            p(route.start),
            p(route.c1),
            p(route.c2),
            p(route.end),
            n(EDGE_LINE),
        );
        let mut heads = Vec::new();
        if edge.arrow != super::scene::Arrow::None {
            heads.push(route.end_head());
        }
        if edge.arrow == super::scene::Arrow::Both {
            heads.push(route.start_head());
        }
        for head in heads {
            let points: Vec<String> = head
                .iter()
                .map(|pt| format!("{},{}", n(pt.0), n(pt.1)))
                .collect();
            let _ = write!(
                self.out,
                r#"<polygon points="{}" fill="{colour}"/>"#,
                points.join(" ")
            );
        }
        if let Some(label) = &edge.label {
            self.edge_label(label, route.at(0.5), edge.colour);
        }
        self.out.push_str("</g>");
    }

    fn item(&mut self, item: &Item) {
        let kind = match &item.kind {
            Kind::Stroke { .. } => "stroke",
            Kind::Note { .. } => "note",
            Kind::Text { .. } => "text",
            Kind::Shape { .. } => "shape",
            Kind::Image { .. } => "image",
            Kind::Frame { .. } => "frame",
            Kind::Placeholder { .. } => "placeholder",
        };
        let _ = write!(self.out, r#"<g data-id="{}" data-kind="{kind}">"#, item.id);
        let b = item.bx;
        match &item.kind {
            Kind::Stroke {
                points,
                width,
                colour,
            } => self.stroke(b, points, *width, *colour),
            Kind::Note {
                fill,
                opacity,
                words,
            } => self.note(b, *fill, *opacity, words.as_ref()),
            Kind::Text { words } => self.text_box(b, words),
            Kind::Shape {
                shape,
                flip_x,
                flip_y,
            } => self.shape(b, *shape, (*flip_x, *flip_y)),
            Kind::Image {
                picture: Some(pic), ..
            } => self.image(b, pic),
            Kind::Image { picture: None, .. } => self.placeholder(b, "image"),
            Kind::Frame {
                fill,
                opacity,
                title,
            } => self.frame(b, *fill, *opacity, title.as_deref()),
            Kind::Placeholder { label } => self.placeholder(b, label),
        }
        self.out.push_str("</g>");
    }

    fn image(&mut self, b: Bx, pic: &super::scene::Picture) {
        let encoded = pic.bytes.len().div_ceil(3) * 4;
        if self.out.len() + encoded > MAX_SVG_BYTES {
            self.work.truncated = true;
            return self.placeholder(b, "image");
        }
        let _ = write!(
            self.out,
            r#"<image x="{}" y="{}" width="{}" height="{}" preserveAspectRatio="none" href="data:{};base64,{}"/>"#,
            n(b.x),
            n(b.y),
            n(b.w),
            n(b.h),
            pic.mime,
            STANDARD.encode(&pic.bytes),
        );
    }

    fn stroke(&mut self, b: Bx, points: &[f32], width: f32, colour: Rgb) {
        let count = points.len() / 2;
        if count == 0 {
            return;
        }
        if !self.work.take_points(count) {
            return self.placeholder(b, "stroke");
        }
        let at = |i: usize| {
            (
                b.x + f64::from(points[2 * i]),
                b.y + f64::from(points[2 * i + 1]),
            )
        };
        let mut d = format!("M {} {}", n(at(0).0), n(at(0).1));
        if count == 1 {
            let _ = write!(d, " L {} {}", n(at(0).0), n(at(0).1));
        }
        for i in 1..count.saturating_sub(1) {
            let (c, next) = (at(i), at(i + 1));
            let _ = write!(
                d,
                " Q {} {} {} {}",
                n(c.0),
                n(c.1),
                n((c.0 + next.0) / 2.0),
                n((c.1 + next.1) / 2.0)
            );
        }
        if count > 1 {
            let last = at(count - 1);
            let _ = write!(d, " L {} {}", n(last.0), n(last.1));
        }
        let _ = write!(
            self.out,
            r#"<path d="{d}" fill="none" stroke="{}" stroke-width="{}" stroke-linecap="round" stroke-linejoin="round"/>"#,
            colour.hex(),
            n(f64::from(width).max(MIN_INK_PX / self.view.scale)),
        );
    }

    fn shape(&mut self, b: Bx, shape: ShapeKind, flip: (bool, bool)) {
        let outline = SHAPE_OUTLINE.max(MIN_INK_PX / self.view.scale);
        let style = format!(
            r#"fill="none" stroke="{}" stroke-width="{}""#,
            palette::SHAPE.hex(),
            n(outline)
        );
        match shape {
            ShapeKind::Rectangle => {
                let _ = write!(
                    self.out,
                    r#"<rect x="{}" y="{}" width="{}" height="{}" {style}/>"#,
                    n(b.x),
                    n(b.y),
                    n(b.w),
                    n(b.h)
                );
            }
            ShapeKind::Ellipse => {
                let _ = write!(
                    self.out,
                    r#"<ellipse cx="{}" cy="{}" rx="{}" ry="{}" {style}/>"#,
                    n(b.x + b.w / 2.0),
                    n(b.y + b.h / 2.0),
                    n(b.w / 2.0),
                    n(b.h / 2.0)
                );
            }
            ShapeKind::Line | ShapeKind::Arrow => {
                let tail = (
                    b.x + if flip.0 { b.w } else { 0.0 },
                    b.y + if flip.1 { b.h } else { 0.0 },
                );
                let head = (
                    b.x + if flip.0 { 0.0 } else { b.w },
                    b.y + if flip.1 { 0.0 } else { b.h },
                );
                let _ = write!(
                    self.out,
                    r#"<line x1="{}" y1="{}" x2="{}" y2="{}" stroke-linecap="butt" {style}/>"#,
                    n(tail.0),
                    n(tail.1),
                    n(head.0),
                    n(head.1)
                );
                if shape == ShapeKind::Arrow {
                    let length = (10.0_f64).max(9.0 / self.view.scale);
                    self.arrowhead(tail, head, length, &style);
                }
            }
        }
    }

    fn arrowhead(&mut self, from: Pt, to: Pt, length: f64, style: &str) {
        let (dx, dy) = (to.0 - from.0, to.1 - from.1);
        if dx.hypot(dy) == 0.0 {
            return;
        }
        let angle = dy.atan2(dx);
        for turn in [-0.5, 0.5] {
            let _ = write!(
                self.out,
                r#"<line x1="{}" y1="{}" x2="{}" y2="{}" {style}/>"#,
                n(to.0),
                n(to.1),
                n(to.0 - (angle + turn).cos() * length),
                n(to.1 - (angle + turn).sin() * length),
            );
        }
    }

    pub(super) fn placeholder(&mut self, b: Bx, label: &str) {
        let _ = write!(
            self.out,
            r#"<rect x="{}" y="{}" width="{}" height="{}" rx="6" fill="{}" stroke="{}" stroke-width="1.5"/>"#,
            n(b.x),
            n(b.y),
            n(b.w),
            n(b.h),
            palette::PLACEHOLDER_FILL.hex(),
            palette::PLACEHOLDER_LINE.hex(),
        );
        let size = 14.0_f32;
        let shown = super::text::wrap(label, size, (b.w - 8.0).max(0.0) as f32, 1);
        if let Some(line) = shown
            .first()
            .filter(|_| b.w >= 40.0 && b.h >= f64::from(size) * 1.6)
        {
            let top = b.y + (b.h - f64::from(size * 1.3)) / 2.0;
            self.text_line(line, b.x + 4.0, top, (size, 1.3), palette::PLACEHOLDER_LINE);
        }
    }
}

#[cfg(test)]
mod tests;
