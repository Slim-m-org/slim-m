// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tests of the SVG writer: escaping, culling, the work budget and the stop signal.

use super::*;

#[test]
fn numbers_drop_trailing_zeros_and_negative_zero() {
    assert_eq!(n(12.0), "12");
    assert_eq!(n(1.5), "1.5");
    assert_eq!(n(-0.001), "0");
    assert_eq!(n(0.126), "0.13");
}

fn heavy_scene() -> Scene {
    use super::super::scene::Words;
    let words = Words {
        text: "word ".repeat(800),
        size: 8.0,
        ink: palette::TEXT_INK,
    };
    let item = |i: usize| Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: (i % 60) as f64 * 40.0,
            y: (i / 60) as f64 * 400.0,
            w: 17.0,
            h: 2000.0,
        },
        kind: Kind::Note {
            fill: palette::NOTE,
            opacity: 0.18,
            words: Some(words.clone()),
        },
    };
    Scene {
        items: (0..1_500).map(item).collect(),
        ..Scene::default()
    }
}

fn whole_board() -> View {
    View {
        min_x: BOARD_MIN_X,
        min_y: BOARD_MIN_Y,
        w: 3840.0,
        h: 2160.0,
        scale: 0.5,
    }
}

fn in_a_minute() -> Cancel {
    Cancel::new(std::time::Instant::now() + std::time::Duration::from_secs(60))
}

#[test]
fn a_render_told_to_stop_writes_nothing_more() {
    let cancel = in_a_minute();
    cancel.stop();
    assert_eq!(
        write(&heavy_scene(), &whole_board(), &cancel).err(),
        Some(Cancelled)
    );
    let past = Cancel::new(std::time::Instant::now());
    assert_eq!(
        write(&heavy_scene(), &whole_board(), &past).err(),
        Some(Cancelled)
    );
}

#[test]
fn a_pathological_board_is_cut_by_the_budget_and_stays_under_the_cap() {
    let written = write(&heavy_scene(), &whole_board(), &in_a_minute()).unwrap();
    assert!(written.truncated);
    assert!(written.svg.len() <= MAX_SVG_BYTES, "{}", written.svg.len());
    let lines = written.svg.matches("<text ").count();
    assert!(lines <= super::super::budget::MAX_TEXT_LINES, "{lines}");
}

fn notes_with_text(svg: &str) -> usize {
    svg.split("<g data-id")
        .filter(|g| g.contains("<text "))
        .count()
}

#[test]
fn the_text_budget_is_spent_across_notes_not_per_note() {
    let written = write(&heavy_scene(), &whole_board(), &in_a_minute()).unwrap();
    let spent = super::super::budget::MAX_TEXT_CHARS / "word ".repeat(800).len();
    assert!(
        notes_with_text(&written.svg) <= spent + 1,
        "{}",
        notes_with_text(&written.svg)
    );
}

#[test]
fn only_the_lines_inside_the_region_are_written() {
    let view = View {
        min_x: 0.0,
        min_y: 200.0,
        w: 100.0,
        h: 100.0,
        scale: 1.0,
    };
    let written = write(&heavy_scene(), &view, &in_a_minute()).unwrap();
    let lines = written.svg.matches("<text ").count();
    assert!(lines > 0 && lines <= 3 * 12, "{lines}");
}

#[test]
fn the_line_budget_caps_many_short_notes() {
    use super::super::scene::Words;
    let words = Words {
        text: "a\n".repeat(100),
        size: 8.0,
        ink: palette::TEXT_INK,
    };
    let item = |i: usize| Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: (i % 80) as f64 * 40.0,
            y: (i / 80) as f64 * 400.0,
            w: 30.0,
            h: 390.0,
        },
        kind: Kind::Note {
            fill: palette::NOTE,
            opacity: 0.18,
            words: Some(words.clone()),
        },
    };
    let scene = Scene {
        items: (0..400).map(item).collect(),
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    let lines = written.svg.matches("<text ").count();
    assert!(written.truncated);
    assert_eq!(lines, super::super::budget::MAX_TEXT_LINES);
}

#[test]
fn pictures_past_the_byte_cap_become_boxes() {
    use super::super::scene::Picture;
    let picture = Picture {
        mime: "image/png",
        bytes: vec![7; 3_000_000].into(),
        pixels: 1,
    };
    let item = |i: usize| Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: i as f64 * 20.0,
            y: 0.0,
            w: 10.0,
            h: 10.0,
        },
        kind: Kind::Image {
            picture: Some(picture.clone()),
            attachment: String::new(),
        },
    };
    let scene = Scene {
        items: (0..6).map(item).collect(),
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    assert!(written.truncated);
    assert!(written.svg.len() <= MAX_SVG_BYTES, "{}", written.svg.len());
    assert!(written.svg.matches("<image ").count() < 6);
}

#[test]
fn objects_outside_the_region_are_not_written() {
    let view = View {
        min_x: 0.0,
        min_y: 0.0,
        w: 100.0,
        h: 100.0,
        scale: 1.0,
    };
    let written = write(&heavy_scene(), &view, &in_a_minute()).unwrap();
    assert_eq!(
        written.svg.matches("data-kind=\"note\"").count(),
        3,
        "{}",
        written.svg.len()
    );
}

#[test]
fn text_is_escaped_and_controls_are_dropped() {
    assert_eq!(
        escape("a<b>&\"'\u{7}c\nd"),
        "a&lt;b&gt;&amp;&quot;&apos;c d"
    );
}

#[test]
fn board_sized_notes_stop_when_the_pixel_pool_is_spent() {
    let note = |_| Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: BOARD_MIN_X,
            y: BOARD_MIN_Y,
            w: 3840.0,
            h: 2160.0,
        },
        kind: Kind::Note {
            fill: palette::NOTE,
            opacity: 0.5,
            words: None,
        },
    };
    let scene = Scene {
        items: (0..500).map(note).collect(),
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    assert!(written.truncated);
    let drawn = written.svg.matches(r#"data-kind="note""#).count();
    assert!((10..70).contains(&drawn), "{drawn}");
}

fn stroke_item(bx: Bx, points: Vec<f32>, width: f32) -> Item {
    Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx,
        kind: Kind::Stroke {
            points,
            width,
            colour: palette::ANNOTATION,
        },
    }
}

#[test]
fn strokes_are_charged_by_ink_not_by_their_stored_box() {
    let tiny = Bx {
        x: 0.0,
        y: 0.0,
        w: 1.0,
        h: 1.0,
    };
    let board_wide = vec![0.0, 0.0, 3800.0, 2000.0, 0.0, 0.0, 3800.0, 2000.0];
    let items = (0..5_000)
        .map(|_| stroke_item(tiny, board_wide.clone(), 256.0))
        .collect();
    let scene = Scene {
        items,
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    assert!(written.truncated);
    assert!(written.svg.matches(r#"data-kind="stroke""#).count() < 5_000);
}

#[test]
fn a_thin_outline_is_charged_for_its_outline_not_its_box() {
    let shape = |_| Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: BOARD_MIN_X,
            y: BOARD_MIN_Y,
            w: 3840.0,
            h: 2160.0,
        },
        kind: Kind::Shape {
            shape: ShapeKind::Rectangle,
            flip_x: false,
            flip_y: false,
        },
    };
    let scene = Scene {
        items: (0..150).map(shape).collect(),
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    assert!(!written.truncated);
}

#[test]
fn board_wide_edges_spend_the_pixel_pool() {
    use super::super::scene::{Arrow, Edge, End};
    let edge = |_| Edge {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        from: End::Free(BOARD_MIN_X + 10.0, BOARD_MIN_Y + 10.0),
        to: End::Free(BOARD_MIN_X + 3830.0, BOARD_MIN_Y + 2150.0),
        colour: palette::ANNOTATION,
        arrow: Arrow::None,
        label: None,
    };
    let scene = Scene {
        edges: (0..5_000).map(edge).collect(),
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    assert!(written.truncated);
    let drawn = written.svg.matches(r#"data-kind="edge""#).count();
    assert!((1..1_500).contains(&drawn), "{drawn}");
}

#[test]
fn board_sized_pictures_cost_more_than_boxes() {
    use super::super::scene::Picture;
    let bytes: std::sync::Arc<[u8]> = std::sync::Arc::from(vec![0_u8; 16]);
    let picture = |_| Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: BOARD_MIN_X,
            y: BOARD_MIN_Y,
            w: 3840.0,
            h: 2160.0,
        },
        kind: Kind::Image {
            picture: Some(Picture {
                mime: "image/png",
                bytes: bytes.clone(),
                pixels: 64 * 64,
            }),
            attachment: String::new(),
        },
    };
    let scene = Scene {
        items: (0..100).map(picture).collect(),
        ..Scene::default()
    };
    let written = write(&scene, &whole_board(), &in_a_minute()).unwrap();
    assert!(written.truncated);
    let drawn = written.svg.matches(r#"data-kind="image""#).count();
    assert!((1..5).contains(&drawn), "{drawn}");
}

#[test]
fn one_picture_over_the_whole_board_is_drawn_at_the_default_scale() {
    use super::super::{plan, scene::Picture};
    let picture = Item {
        id: crate::ids::CanvasObjectId(uuid::Uuid::nil()),
        bx: Bx {
            x: BOARD_MIN_X,
            y: BOARD_MIN_Y,
            w: 3840.0,
            h: 2160.0,
        },
        kind: Kind::Image {
            picture: Some(Picture {
                mime: "image/jpeg",
                bytes: vec![0; 16].into(),
                pixels: 1280 * 720,
            }),
            attachment: String::new(),
        },
    };
    let scene = Scene {
        items: vec![picture],
        ..Scene::default()
    };
    let view = plan::plan([None; 4], None).unwrap();
    let written = write(&scene, &view, &in_a_minute()).unwrap();
    assert_eq!(written.svg.matches("<image ").count(), 1);
    assert!(!written.truncated);
}
