// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An SVG this module wrote, rasterised to PNG with the bundled font and no access to files or the network.

use std::sync::{Arc, LazyLock};

use image::ImageEncoder as _;
use image::codecs::png::{CompressionType, FilterType, PngEncoder};
use resvg::tiny_skia::{Pixmap, Transform};
use resvg::usvg::{self, fontdb};

use super::budget::Cancel;
use super::text;

static FONTS: LazyLock<Arc<fontdb::Database>> = LazyLock::new(|| {
    let mut db = fontdb::Database::new();
    db.load_font_data(text::FONT_BYTES.to_vec());
    Arc::new(db)
});

/// Why a render did not produce a PNG.
#[derive(Debug)]
pub enum RasterError {
    Parse(usvg::Error),
    Cancelled,
    Pixmap,
    Encode(String),
}

/// The objects of `tree` in paint order and the transform they are drawn under.
///
/// usvg puts them all in one group whenever the viewBox is offset or scaled; stepping into it is what lets a render stop between objects.
/// [`super::svg::write`] always writes a background and a board frame, so a lone group is that wrapper.
fn objects(tree: &usvg::Tree) -> (&[usvg::Node], Transform) {
    match tree.root().children() {
        [usvg::Node::Group(wrapper)] => (wrapper.children(), wrapper.transform()),
        children => (children, Transform::identity()),
    }
}

/// `svg` as a PNG of `width` by `height` pixels, checking `cancel` between top-level objects so no one object overruns a deadline by more than its own cost.
pub fn png(svg: &str, width: u32, height: u32, cancel: &Cancel) -> Result<Vec<u8>, RasterError> {
    let mut options = usvg::Options {
        font_family: text::FAMILY.to_owned(),
        fontdb: Arc::clone(&FONTS),
        ..usvg::Options::default()
    };
    // The only pictures are data URLs this server embedded; a path is never read.
    options.image_href_resolver.resolve_string = Box::new(|_, _| None);
    let tree = usvg::Tree::from_str(svg, &options).map_err(RasterError::Parse)?;
    let mut pixmap = Pixmap::new(width, height).ok_or(RasterError::Pixmap)?;
    let mut target = pixmap.as_mut();
    let (nodes, placed) = objects(&tree);
    for node in nodes {
        cancel.check().map_err(|_| RasterError::Cancelled)?;
        // render_node moves the node's layer to the origin, so put it back where it sits.
        let Some(bbox) = node.abs_layer_bounding_box() else {
            continue;
        };
        resvg::render_node(node, placed.pre_translate(bbox.x(), bbox.y()), &mut target);
    }
    cancel.check().map_err(|_| RasterError::Cancelled)?;
    encode(pixmap)
}

/// Fast compression: the encoder tiny-skia brings took longer than the drawing on a photo over the whole board, past the deadline together.
fn encode(pixmap: Pixmap) -> Result<Vec<u8>, RasterError> {
    let (width, height) = (pixmap.width(), pixmap.height());
    let mut out = Vec::new();
    PngEncoder::new_with_quality(&mut out, CompressionType::Fast, FilterType::Adaptive)
        .write_image(
            &pixmap.take_demultiplied(),
            width,
            height,
            image::ExtendedColorType::Rgba8,
        )
        .map_err(|err| RasterError::Encode(err.to_string()))?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::*;

    const SVG: &str = r##"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="30" viewBox="0 0 40 30"><rect width="40" height="30" fill="#ffffff"/><g><rect x="5" y="4" width="20" height="10" fill="#ff0000" opacity="0.5"/><circle cx="30" cy="20" r="6" fill="none" stroke="#0000ff" stroke-width="3"/></g></svg>"##;

    fn live() -> Cancel {
        Cancel::new(Instant::now() + Duration::from_secs(60))
    }

    /// [`SVG`]'s objects under another viewBox, at `width` by `height` output pixels.
    fn seen_through(view_box: &str, width: u32, height: u32) -> String {
        SVG.replacen(
            r#"width="40" height="30" viewBox="0 0 40 30""#,
            &format!(r#"width="{width}" height="{height}" viewBox="{view_box}""#),
            1,
        )
    }

    fn parsed(svg: &str) -> usvg::Tree {
        usvg::Tree::from_str(svg, &usvg::Options::default()).unwrap()
    }

    fn whole_tree(svg: &str, width: u32, height: u32) -> Vec<u8> {
        let mut pixmap = Pixmap::new(width, height).unwrap();
        resvg::render(&parsed(svg), Transform::identity(), &mut pixmap.as_mut());
        encode(pixmap).unwrap()
    }

    #[test]
    fn drawing_one_object_at_a_time_matches_drawing_the_whole_tree() {
        for (view_box, width, height) in [
            ("0 0 40 30", 40, 30),
            ("-10 -5 40 30", 40, 30),
            ("-10 -5 40 30", 80, 60),
        ] {
            let svg = seen_through(view_box, width, height);
            assert_eq!(objects(&parsed(&svg)).0.len(), 2, "{view_box} {width}");
            assert_eq!(
                png(&svg, width, height, &live()).unwrap(),
                whole_tree(&svg, width, height),
                "{view_box} {width}"
            );
        }
    }

    #[test]
    fn the_png_holds_the_drawn_pixels() {
        let png = image::load_from_memory(&png(SVG, 40, 30, &live()).unwrap()).unwrap();
        assert_eq!((png.width(), png.height()), (40, 30));
        let png = png.to_rgba8();
        assert_eq!(png.get_pixel(0, 0).0, [255, 255, 255, 255]);
        assert_eq!(png.get_pixel(30, 13).0, [0, 0, 255, 255]);
    }

    #[test]
    fn a_stopped_render_draws_nothing_more() {
        let cancel = live();
        cancel.stop();
        assert!(matches!(
            png(SVG, 40, 30, &cancel),
            Err(RasterError::Cancelled)
        ));
    }
}
