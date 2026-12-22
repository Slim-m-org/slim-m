// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Drawing text: notes, text boxes and edge labels, one `<text>` per laid-out line.

use std::fmt::Write as _;

use super::palette::{self, Rgb};
use super::route::Pt;
use super::scene::{Bx, Words};
use super::svg::{MIN_INK_PX, Writer, escape, n};
use super::text;

const NOTE_PAD: f32 = 8.0;
const NOTE_LINE_HEIGHT: f32 = 1.3;
const TEXT_PAD: f32 = 4.0;
const TEXT_LINE_HEIGHT: f32 = 1.3;
/// Text smaller than this on screen is a smudge, so it is not drawn.
const MIN_TEXT_PX: f64 = MIN_INK_PX;
const LABEL_SIZE: f32 = 14.0;
const LABEL_LINE_HEIGHT: f32 = 1.2;
const LABEL_MAX_WIDTH: f32 = 360.0;

impl Writer {
    /// One line of text whose top is `top`, the baseline placed as the app's text layout does.
    ///
    /// `face` is the font size and its line height as a multiple of it.
    pub(super) fn text_line(&mut self, line: &str, x: f64, top: f64, face: (f32, f32), ink: Rgb) {
        let (size, line_height) = face;
        let (ascent, descent) = text::ascent_descent();
        let line_box = size * line_height;
        let baseline =
            top + f64::from((line_box - (ascent + descent) * size) / 2.0 + ascent * size);
        let _ = write!(
            self.out,
            r#"<text x="{}" y="{}" font-family="{}" font-size="{}" fill="{}" xml:space="preserve">{}</text>"#,
            n(x),
            n(baseline),
            text::FAMILY,
            n(f64::from(size)),
            ink.hex(),
            escape(line),
        );
    }

    /// The lines that fall inside the region, within what is left of the line budget.
    fn lines_in_view(&mut self, lines: &[String], at: Pt, face: (f32, f32), ink: Rgb) {
        let step = f64::from(face.0 * face.1);
        for (i, line) in lines.iter().enumerate() {
            let top = at.1 + i as f64 * step;
            if top + step < self.view.min_y {
                continue;
            }
            if top > self.view.max_y() || !self.work.take_lines(1) {
                break;
            }
            self.text_line(line, at.0, top, face, ink);
        }
    }

    pub(super) fn note(&mut self, b: Bx, fill: Rgb, opacity: f32, words: Option<&Words>) {
        let _ = write!(
            self.out,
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
        if b.w <= pad * 2.0
            || b.h <= pad * 2.0
            || f64::from(words.size) * self.view.scale < MIN_TEXT_PX
            || !self.work.take_chars(words.text.len())
        {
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
        let face = (words.size, NOTE_LINE_HEIGHT);
        self.lines_in_view(&lines, (b.x + pad, b.y + pad), face, words.ink);
    }

    /// A frame's wash, border and one-line title.
    pub(super) fn frame(&mut self, b: Bx, fill: Rgb, opacity: f32, title: Option<&str>) {
        let _ = write!(
            self.out,
            r#"<rect x="{}" y="{}" width="{}" height="{}" rx="6" fill="{}" fill-opacity="{opacity}" stroke="{}" stroke-opacity="0.4" stroke-width="1.5"/>"#,
            n(b.x),
            n(b.y),
            n(b.w),
            n(b.h),
            fill.hex(),
            fill.hex(),
        );
        let Some(title) = title else { return };
        let pad = f64::from(NOTE_PAD);
        if b.w <= pad * 2.0
            || f64::from(LABEL_SIZE) * self.view.scale < MIN_TEXT_PX
            || !self.work.take_chars(title.len())
        {
            return;
        }
        let shown = text::wrap(title, LABEL_SIZE, (b.w - pad * 2.0) as f32, 1);
        if let Some(line) = shown.first() {
            let face = (LABEL_SIZE, LABEL_LINE_HEIGHT);
            self.text_line(line, b.x + pad, b.y + pad, face, palette::EDGE_INK);
        }
    }

    pub(super) fn text_box(&mut self, b: Bx, words: &Words) {
        let pad = f64::from(TEXT_PAD);
        if b.w <= pad * 2.0
            || f64::from(words.size) * self.view.scale < MIN_TEXT_PX
            || !self.work.take_chars(words.text.len())
        {
            return;
        }
        let line_box = f64::from(words.size * TEXT_LINE_HEIGHT);
        let max_lines = ((b.h - pad) / line_box).ceil().max(0.0) as usize;
        let lines = text::wrap(&words.text, words.size, (b.w - pad * 2.0) as f32, max_lines);
        let face = (words.size, TEXT_LINE_HEIGHT);
        self.lines_in_view(&lines, (b.x + pad, b.y + pad), face, words.ink);
    }

    pub(super) fn edge_label(&mut self, label: &str, centre: Pt, ink: Rgb) {
        let shown = text::wrap(label, LABEL_SIZE, LABEL_MAX_WIDTH, 1).remove(0);
        let (tw, line_box) = (
            text::width(&shown, LABEL_SIZE),
            LABEL_SIZE * LABEL_LINE_HEIGHT,
        );
        let (cw, ch) = (f64::from(tw) + 16.0, f64::from(line_box) + 6.0);
        let _ = write!(
            self.out,
            r#"<rect x="{}" y="{}" width="{}" height="{}" rx="8" fill="{}" stroke="{}" stroke-opacity="0.5" stroke-width="1"/>"#,
            n(centre.0 - cw / 2.0),
            n(centre.1 - ch / 2.0),
            n(cw),
            n(ch),
            palette::LABEL_FILL.hex(),
            ink.hex(),
        );
        let top = centre.1 - f64::from(line_box) / 2.0;
        let face = (LABEL_SIZE, LABEL_LINE_HEIGHT);
        self.text_line(&shown, centre.0 - f64::from(tw) / 2.0, top, face, ink);
    }
}
