// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A [`Scene`] written as SVG in world units, text as one `<text>` per laid-out line.

use std::fmt::Write as _;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;

use super::palette::{self, Rgb};
use super::route::{self, Pt};
use super::scene::{Bx, End, Item, Kind, Scene, ShapeKind, Words};
use super::text;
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

const NOTE_PAD: f32 = 8.0;
const NOTE_LINE_HEIGHT: f32 = 1.3;
const TEXT_PAD: f32 = 4.0;
const TEXT_LINE_HEIGHT: f32 = 1.3;
/// Text smaller than this on screen is a smudge, so it is not drawn.
const MIN_TEXT_PX: f64 = 1.5;
const MIN_INK_PX: f64 = 1.5;
const EDGE_LINE: f64 = 2.5;
const LABEL_SIZE: f32 = 14.0;
const LABEL_LINE_HEIGHT: f32 = 1.2;
const LABEL_MAX_WIDTH: f32 = 360.0;

fn n(value: f64) -> String {
    let mut s = format!("{value:.2}");
    if s.contains('.') {
        s.truncate(s.trim_end_matches('0').trim_end_matches('.').len());
    }
    if s == "-0" { "0".to_owned() } else { s }
}

fn escape(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for c in raw.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\t' | '\n' | '\r' => out.push(' '),
            c if c.is_control() => {}
            c => out.push(c),
        }
    }
    out
}

/// One line of text whose top is `top`, the baseline placed as the app's text layout does.
fn text_line(
    out: &mut String,
    line: &str,
    x: f64,
    top: f64,
    size: f32,
    line_height: f32,
    ink: Rgb,
) {
    let (ascent, descent) = text::ascent_descent();
    let line_box = size * line_height;
    let baseline = top + f64::from((line_box - (ascent + descent) * size) / 2.0 + ascent * size);
    let _ = write!(
        out,
        r#"<text x="{}" y="{}" font-family="{}" font-size="{}" fill="{}" xml:space="preserve">{}</text>"#,
        n(x),
        n(baseline),
        text::FAMILY,
        n(f64::from(size)),
        ink.hex(),
        escape(line),
    );
}

/// The whole board as an SVG document.
pub fn write(scene: &Scene, view: &View) -> String {
    let (pw, ph) = view.pixels();
    let mut out = String::with_capacity(16 * 1024);
    let _ = write!(
        out,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{pw}" height="{ph}" viewBox="{} {} {} {}">"#,
        n(view.min_x),
        n(view.min_y),
        n(view.w),
        n(view.h),
    );
    let _ = write!(
        out,
        r#"<rect x="{}" y="{}" width="{}" height="{}" fill="{}"/>"#,
        n(view.min_x),
        n(view.min_y),
        n(view.w),
        n(view.h),
        palette::BACKGROUND.hex(),
    );
    board_frame(&mut out, view);
    for edge in &scene.edges {
        write_edge(&mut out, scene, edge);
    }
    for item in &scene.items {
        write_item(&mut out, item, view);
    }
    out.push_str("</svg>");
    out
}

fn board_frame(out: &mut String, view: &View) {
    let _ = write!(
        out,
        r#"<rect x="{}" y="{}" width="{}" height="{}" fill="none" stroke="{}" stroke-width="{}"/>"#,
        n(BOARD_MIN_X),
        n(BOARD_MIN_Y),
        n(BOARD_MAX_X - BOARD_MIN_X),
        n(BOARD_MAX_Y - BOARD_MIN_Y),
        palette::BOARD_FRAME.hex(),
        n(MIN_INK_PX / view.scale),
    );
}

fn write_edge(out: &mut String, scene: &Scene, edge: &super::scene::Edge) {
    let box_of = |end: &End| match end {
        End::Attached(id, _) => scene.boxes.get(id).copied(),
        End::Free(..) => None,
    };
    let Some(route) = route::route(&edge.from, &edge.to, box_of(&edge.from), box_of(&edge.to))
    else {
        return;
    };
    let colour = edge.colour.hex();
    let p = |pt: Pt| format!("{} {}", n(pt.0), n(pt.1));
    let _ = write!(
        out,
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
            out,
            r#"<polygon points="{}" fill="{colour}"/>"#,
            points.join(" ")
        );
    }
    if let Some(label) = &edge.label {
        edge_label(out, label, route.at(0.5), edge.colour);
    }
    out.push_str("</g>");
}

fn edge_label(out: &mut String, label: &str, centre: Pt, ink: Rgb) {
    let shown = text::wrap(label, LABEL_SIZE, LABEL_MAX_WIDTH, 1).remove(0);
    let (tw, line_box) = (
        text::width(&shown, LABEL_SIZE),
        LABEL_SIZE * LABEL_LINE_HEIGHT,
    );
    let (cw, ch) = (f64::from(tw) + 16.0, f64::from(line_box) + 6.0);
    let _ = write!(
        out,
        r#"<rect x="{}" y="{}" width="{}" height="{}" rx="8" fill="{}" stroke="{}" stroke-opacity="0.5" stroke-width="1"/>"#,
        n(centre.0 - cw / 2.0),
        n(centre.1 - ch / 2.0),
        n(cw),
        n(ch),
        palette::LABEL_FILL.hex(),
        ink.hex(),
    );
    text_line(
        out,
        &shown,
        centre.0 - f64::from(tw) / 2.0,
        centre.1 - f64::from(line_box) / 2.0,
        LABEL_SIZE,
        LABEL_LINE_HEIGHT,
        ink,
    );
}

fn write_item(out: &mut String, item: &Item, view: &View) {
    let kind = match &item.kind {
        Kind::Stroke { .. } => "stroke",
        Kind::Note { .. } => "note",
        Kind::Text { .. } => "text",
        Kind::Shape { .. } => "shape",
        Kind::Image { .. } => "image",
        Kind::Placeholder { .. } => "placeholder",
    };
    let _ = write!(out, r#"<g data-id="{}" data-kind="{kind}">"#, item.id);
    let b = item.bx;
    match &item.kind {
        Kind::Stroke {
            points,
            width,
            colour,
        } => stroke(out, b, points, *width, *colour, view),
        Kind::Note {
            fill,
            opacity,
            words,
        } => note(out, b, *fill, *opacity, words.as_ref(), view),
        Kind::Text { words } => text_box(out, b, words, view),
        Kind::Shape {
            shape,
            flip_x,
            flip_y,
        } => shape_item(out, b, *shape, (*flip_x, *flip_y), view),
        Kind::Image {
            picture: Some(pic), ..
        } => {
            let _ = write!(
                out,
                r#"<image x="{}" y="{}" width="{}" height="{}" preserveAspectRatio="none" href="data:{};base64,{}"/>"#,
                n(b.x),
                n(b.y),
                n(b.w),
                n(b.h),
                pic.mime,
                STANDARD.encode(&pic.bytes),
            );
        }
        Kind::Image { picture: None, .. } => placeholder(out, b, "image"),
        Kind::Placeholder { label } => placeholder(out, b, label),
    }
    out.push_str("</g>");
}

fn stroke(out: &mut String, b: Bx, points: &[f32], width: f32, colour: Rgb, view: &View) {
    let count = points.len() / 2;
    if count == 0 {
        return;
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
        out,
        r#"<path d="{d}" fill="none" stroke="{}" stroke-width="{}" stroke-linecap="round" stroke-linejoin="round"/>"#,
        colour.hex(),
        n(f64::from(width).max(MIN_INK_PX / view.scale)),
    );
}

fn note(out: &mut String, b: Bx, fill: Rgb, opacity: f32, words: Option<&Words>, view: &View) {
    let _ = write!(
        out,
        r#"<rect x="{}" y="{}" width="{}" height="{}" rx="6" fill="{}" fill-opacity="{opacity}"/><rect x="{}" y="{}" width="{}" height="{}" rx="5.25" fill="none" stroke="{}" stroke-width="1.5"/>"#,
        n(b.x),
        n(b.y),
        n(b.w),
        n(b.h),
        fill.hex(),
        n(b.x + 0.75),
        n(b.y + 0.75),
        n(b.w - 1.5),
        n(b.h - 1.5),
        fill.hex(),
    );
    let pad = f64::from(NOTE_PAD);
    let Some(words) = words else { return };
    if b.w <= pad * 2.0 || b.h <= pad * 2.0 || f64::from(words.size) * view.scale < MIN_TEXT_PX {
        return;
    }
    let line_box = words.size * NOTE_LINE_HEIGHT;
    let max_lines = (((b.h - pad * 2.0) as f32 / line_box).floor() as usize).max(1);
    let lines = text::wrap(
        &text::plain(&words.text),
        words.size,
        (b.w - pad * 2.0) as f32,
        max_lines,
    );
    for (i, line) in lines.iter().enumerate() {
        let top = b.y + pad + i as f64 * f64::from(line_box);
        text_line(
            out,
            line,
            b.x + pad,
            top,
            words.size,
            NOTE_LINE_HEIGHT,
            words.ink,
        );
    }
}

fn text_box(out: &mut String, b: Bx, words: &Words, view: &View) {
    let pad = f64::from(TEXT_PAD);
    if b.w <= pad * 2.0 || f64::from(words.size) * view.scale < MIN_TEXT_PX {
        return;
    }
    let line_box = f64::from(words.size * TEXT_LINE_HEIGHT);
    let lines = text::wrap(
        &words.text,
        words.size,
        (b.w - pad * 2.0) as f32,
        usize::MAX,
    );
    for (i, line) in lines.iter().enumerate() {
        let top = pad + i as f64 * line_box;
        if top >= b.h {
            break;
        }
        text_line(
            out,
            line,
            b.x + pad,
            b.y + top,
            words.size,
            TEXT_LINE_HEIGHT,
            words.ink,
        );
    }
}

fn shape_item(out: &mut String, b: Bx, shape: ShapeKind, flip: (bool, bool), view: &View) {
    let outline = (2.0_f64).max(MIN_INK_PX / view.scale);
    let colour = palette::SHAPE.hex();
    let style = format!(
        r#"fill="none" stroke="{colour}" stroke-width="{}""#,
        n(outline)
    );
    match shape {
        ShapeKind::Rectangle => {
            let _ = write!(
                out,
                r#"<rect x="{}" y="{}" width="{}" height="{}" {style}/>"#,
                n(b.x),
                n(b.y),
                n(b.w),
                n(b.h)
            );
        }
        ShapeKind::Ellipse => {
            let _ = write!(
                out,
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
                out,
                r#"<line x1="{}" y1="{}" x2="{}" y2="{}" stroke-linecap="butt" {style}/>"#,
                n(tail.0),
                n(tail.1),
                n(head.0),
                n(head.1)
            );
            if shape == ShapeKind::Arrow {
                arrowhead(out, tail, head, (10.0_f64).max(9.0 / view.scale), &style);
            }
        }
    }
}

fn arrowhead(out: &mut String, from: Pt, to: Pt, length: f64, style: &str) {
    let (dx, dy) = (to.0 - from.0, to.1 - from.1);
    if dx.hypot(dy) == 0.0 {
        return;
    }
    let angle = dy.atan2(dx);
    for turn in [-0.5, 0.5] {
        let _ = write!(
            out,
            r#"<line x1="{}" y1="{}" x2="{}" y2="{}" {style}/>"#,
            n(to.0),
            n(to.1),
            n(to.0 - (angle + turn).cos() * length),
            n(to.1 - (angle + turn).sin() * length),
        );
    }
}

fn placeholder(out: &mut String, b: Bx, label: &str) {
    let _ = write!(
        out,
        r#"<rect x="{}" y="{}" width="{}" height="{}" rx="6" fill="{}" stroke="{}" stroke-width="1.5"/>"#,
        n(b.x),
        n(b.y),
        n(b.w),
        n(b.h),
        palette::PLACEHOLDER_FILL.hex(),
        palette::PLACEHOLDER_LINE.hex(),
    );
    let size = 14.0_f32;
    let shown = text::wrap(label, size, (b.w - 8.0).max(0.0) as f32, 1);
    if let Some(line) = shown
        .first()
        .filter(|_| b.w >= 40.0 && b.h >= f64::from(size) * 1.6)
    {
        let top = b.y + (b.h - f64::from(size * 1.3)) / 2.0;
        text_line(
            out,
            line,
            b.x + 4.0,
            top,
            size,
            1.3,
            palette::PLACEHOLDER_LINE,
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_drop_trailing_zeros_and_negative_zero() {
        assert_eq!(n(12.0), "12");
        assert_eq!(n(1.5), "1.5");
        assert_eq!(n(-0.001), "0");
        assert_eq!(n(0.126), "0.13");
    }

    #[test]
    fn text_is_escaped_and_controls_are_dropped() {
        assert_eq!(
            escape("a<b>&\"'\u{7}c\nd"),
            "a&lt;b&gt;&amp;&quot;&apos;c d"
        );
    }
}
