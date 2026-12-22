// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The board render (decision 0147): what a drawn SVG and PNG hold.

use axum::body::Body;
use axum::http::{HeaderMap, Request, StatusCode};
use resvg::usvg::roxmltree::Document;
use serde_json::json;
use tower::ServiceExt;

use crate::canvas_edges::{Rig, rig};

/// The render's process-wide slots and deadline are shared state, so tests that touch them take turns.
pub(crate) static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

pub(crate) struct Answer {
    pub(crate) status: StatusCode,
    pub(crate) headers: HeaderMap,
    pub(crate) body: Vec<u8>,
}

impl Answer {
    pub(crate) fn header(&self, name: &str) -> &str {
        self.headers
            .get(name)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("")
    }

    pub(crate) fn text(&self) -> String {
        String::from_utf8(self.body.clone()).unwrap()
    }
}

impl Rig {
    pub(crate) async fn render_as(&self, token: &str, query: &str, tag: Option<&str>) -> Answer {
        let uri = format!("/channels/{}/canvas/render?{query}", self.channel);
        let mut request = Request::builder()
            .uri(uri)
            .header("authorization", format!("Bearer {token}"));
        if let Some(tag) = tag {
            request = request.header("if-none-match", tag);
        }
        let response = self
            .app
            .clone()
            .oneshot(request.body(Body::empty()).unwrap())
            .await
            .unwrap();
        let (parts, body) = response.into_parts();
        let body = axum::body::to_bytes(body, usize::MAX)
            .await
            .unwrap()
            .to_vec();
        Answer {
            status: parts.status,
            headers: parts.headers,
            body,
        }
    }

    pub(crate) async fn render(&self, query: &str) -> Answer {
        self.render_as(&self.root, query, None).await
    }
}

fn pixel(png: &[u8], x: u32, y: u32) -> [u8; 3] {
    let rgb = image::load_from_memory(png).unwrap().to_rgb8();
    rgb.get_pixel(x, y).0
}

const REGION: &str = "min_x=0&min_y=0&max_x=400&max_y=300";

#[tokio::test]
async fn an_svg_names_every_object_it_draws_and_the_text_in_them() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let note = rig
        .quick(
            "note",
            (20.0, 20.0, 150.0, 90.0),
            json!({ "text": "Hello render", "fill": "green" }),
        )
        .await;
    let other = rig
        .quick(
            "note",
            (250.0, 150.0, 100.0, 60.0),
            json!({ "text": "second" }),
        )
        .await;
    let shape = rig
        .quick(
            "shape",
            (200.0, 20.0, 80.0, 60.0),
            json!({ "shape": "ellipse" }),
        )
        .await;
    let ink = rig
        .quick(
            "stroke",
            (30.0, 200.0, 60.0, 20.0),
            json!({ "points": [0, 0, 30, 20, 60, 0], "color": "pink" }),
        )
        .await;
    let label = rig
        .quick(
            "text",
            (20.0, 130.0, 200.0, 30.0),
            json!({ "text": "a <b> & c", "size": "small" }),
        )
        .await;
    let edge = rig.quick("edge", (0.0, 0.0, 1.0, 1.0), json!({
        "from": { "object_id": note }, "to": { "object_id": other }, "arrow": "end", "label": "links"
    })).await;

    let answer = rig.render(&format!("{REGION}&format=svg")).await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.text());
    assert_eq!(answer.header("content-type"), "image/svg+xml");
    let text = answer.text();
    let doc = Document::parse(&text).unwrap();
    let root = doc.root_element();
    assert_eq!(root.attribute("width"), Some("400"));
    assert_eq!(root.attribute("height"), Some("300"));
    assert_eq!(root.attribute("viewBox"), Some("0 0 400 300"));

    let group = |id: &str| {
        doc.descendants()
            .find(|n| n.attribute("data-id") == Some(id))
            .unwrap_or_else(|| panic!("{id} is drawn"))
    };
    for (id, kind) in [
        (&note, "note"),
        (&other, "note"),
        (&shape, "shape"),
        (&ink, "stroke"),
        (&label, "text"),
        (&edge, "edge"),
    ] {
        assert_eq!(group(id).attribute("data-kind"), Some(kind), "{id}");
    }
    let words = |id: &str| -> String {
        group(id)
            .descendants()
            .filter(|n| n.has_tag_name("text"))
            .filter_map(|n| n.text())
            .collect::<Vec<_>>()
            .join(" ")
    };
    assert_eq!(words(&note), "Hello render");
    assert_eq!(words(&label), "a <b> & c", "markup in text stays text");
    assert_eq!(words(&edge), "links");
    assert!(
        group(&edge)
            .descendants()
            .any(|n| n.has_tag_name("polygon")),
        "the arrowhead"
    );
    let note_fill = group(&note)
        .descendants()
        .find(|n| n.has_tag_name("rect"))
        .unwrap()
        .attribute("fill")
        .unwrap();
    assert_eq!(note_fill, "#6fbf73");
    assert!(
        text.contains("IBM Plex Sans"),
        "the font is named, not embedded"
    );
    assert!(!text.contains("base64"));
}

#[tokio::test]
async fn a_png_has_the_asked_size_and_paints_a_filled_note_where_it_sits() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    rig.quick(
        "note",
        (100.0, 100.0, 200.0, 100.0),
        json!({ "fill": "#ff0000", "fill_opacity": 1 }),
    )
    .await;

    let answer = rig.render(&format!("{REGION}&scale=2")).await;
    assert_eq!(answer.status, StatusCode::OK);
    assert_eq!(answer.header("content-type"), "image/png");
    let decoded = image::load_from_memory(&answer.body).unwrap();
    assert_eq!((decoded.width(), decoded.height()), (800, 600));
    assert_eq!(
        pixel(&answer.body, 400, 300),
        [255, 0, 0],
        "inside the note"
    );
    assert_eq!(
        pixel(&answer.body, 20, 20),
        [0xF7, 0xF8, 0xF9],
        "the board behind it"
    );
    assert_eq!(answer.header("x-canvas-scale"), "2");
    assert_eq!(answer.header("x-canvas-region"), "0,0,400,300");
}

#[tokio::test]
async fn note_text_is_rasterised_with_the_bundled_font() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    rig.quick(
        "note",
        (50.0, 50.0, 330.0, 210.0),
        json!({ "text": "WWWW WWWW WWWW", "fill_opacity": 0 }),
    )
    .await;

    let answer = rig.render(&format!("{REGION}&scale=1")).await;
    let rgb = image::load_from_memory(&answer.body).unwrap().to_rgb8();
    let dark = rgb
        .enumerate_pixels()
        .filter(|(x, y, p)| {
            (58..372).contains(x) && (58..250).contains(y) && p.0.iter().all(|c| *c < 90)
        })
        .count();
    assert!(dark > 200, "glyph pixels, found {dark}");
}

#[tokio::test]
async fn the_whole_board_fits_the_pixel_cap_by_default() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    rig.quick("note", (0.0, 0.0, 200.0, 100.0), json!({ "text": "x" }))
        .await;
    let answer = rig.render("format=png").await;
    assert_eq!(answer.status, StatusCode::OK);
    let decoded = image::load_from_memory(&answer.body).unwrap();
    assert!(u64::from(decoded.width()) * u64::from(decoded.height()) <= 4_000_000);
    assert_eq!(answer.header("x-canvas-region"), "-960,-540,2880,1620");
    let scale: f64 = answer.header("x-canvas-scale").parse().unwrap();
    assert!(scale > 0.5 && scale < 1.0, "{scale}");
}

#[tokio::test]
async fn a_picture_stretched_over_the_whole_board_is_drawn_by_default() {
    use crate::canvas_render_rules::{solid_png, upload};
    let _turn = SERIAL.lock().await;
    // What is drawn is under test, not how fast.
    slimm_server::http::set_picture_budget(std::time::Duration::from_secs(60));
    let rig = rig().await;
    let attachment = upload(&rig, &rig.root, solid_png(1500, [200, 30, 30])).await;
    rig.quick(
        "image",
        (-960.0, -540.0, 3840.0, 2160.0),
        json!({ "attachment": attachment }),
    )
    .await;
    let answer = rig.render("format=svg").await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.text());
    assert_eq!(answer.text().matches("<image ").count(), 1);
    assert_eq!(answer.header("x-canvas-truncated"), "");
}

#[tokio::test]
async fn an_edge_to_an_object_outside_the_region_is_still_drawn() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let near = rig
        .quick("note", (20.0, 20.0, 100.0, 50.0), json!({}))
        .await;
    let far = rig
        .quick("note", (1500.0, 20.0, 100.0, 50.0), json!({}))
        .await;
    let edge = rig
        .quick(
            "edge",
            (0.0, 0.0, 1.0, 1.0),
            json!({ "from": { "object_id": near }, "to": { "object_id": far } }),
        )
        .await;

    let answer = rig.render(&format!("{REGION}&format=svg")).await;
    let text = answer.text();
    let doc = Document::parse(&text).unwrap();
    assert!(
        doc.descendants()
            .any(|n| n.attribute("data-id") == Some(edge.as_str())),
        "the edge runs off the region"
    );
    assert!(
        !doc.descendants()
            .any(|n| n.attribute("data-id") == Some(far.as_str())),
        "its far end is not drawn"
    );
}

#[tokio::test]
async fn a_kind_the_renderer_does_not_draw_is_a_labelled_box() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let frame = rig
        .quick("emoji", (10.0, 10.0, 200.0, 100.0), json!({}))
        .await;
    let answer = rig.render(&format!("{REGION}&format=svg")).await;
    let text = answer.text();
    let doc = Document::parse(&text).unwrap();
    let group = doc
        .descendants()
        .find(|n| n.attribute("data-id") == Some(frame.as_str()))
        .unwrap();
    assert_eq!(group.attribute("data-kind"), Some("placeholder"));
    assert!(group.descendants().any(|n| n.text() == Some("emoji")));
}

#[tokio::test]
async fn a_frame_is_drawn_under_the_notes_it_holds_whatever_its_z_index() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    let note = rig
        .quick(
            "note",
            (30.0, 40.0, 100.0, 60.0),
            json!({ "text": "inside" }),
        )
        .await;
    let frame = rig
        .quick(
            "frame",
            (10.0, 10.0, 300.0, 200.0),
            json!({ "title": "Column" }),
        )
        .await;
    let answer = rig.render(&format!("{REGION}&format=svg")).await;
    let text = answer.text();
    let doc = Document::parse(&text).unwrap();
    let order: Vec<&str> = doc
        .descendants()
        .filter_map(|n| n.attribute("data-id"))
        .collect();
    let at = |id: &str| order.iter().position(|o| *o == id).unwrap();
    assert!(at(frame.as_str()) < at(note.as_str()), "{order:?}");
    let group = doc
        .descendants()
        .find(|n| n.attribute("data-id") == Some(frame.as_str()))
        .unwrap();
    assert_eq!(group.attribute("data-kind"), Some("frame"));
    assert!(group.descendants().any(|n| n.text() == Some("Column")));
}

#[tokio::test]
async fn a_character_xml_forbids_in_a_note_does_not_break_either_format() {
    let _turn = SERIAL.lock().await;
    let rig = rig().await;
    rig.quick(
        "note",
        (100.0, 100.0, 200.0, 100.0),
        json!({ "text": "a\u{FFFF}b\u{FFFE}c" }),
    )
    .await;

    let png = rig.render(REGION).await;
    assert_eq!(png.status, StatusCode::OK);
    let svg = rig.render(&format!("{REGION}&format=svg")).await;
    assert_eq!(svg.status, StatusCode::OK);
    let text = svg.text();
    let doc = Document::parse(&text).expect("the SVG is well-formed XML");
    assert!(doc.descendants().any(|n| n.text() == Some("abc")));
}
