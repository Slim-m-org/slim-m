// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An SVG this module wrote, rasterised to PNG with the bundled font and no access to files or the network.

use std::sync::{Arc, LazyLock};

use resvg::tiny_skia::{Pixmap, Transform};
use resvg::usvg::{self, fontdb};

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
    Pixmap,
    Encode(String),
}

/// `svg` as a PNG of `width` by `height` pixels.
pub fn png(svg: &str, width: u32, height: u32) -> Result<Vec<u8>, RasterError> {
    let mut options = usvg::Options {
        font_family: text::FAMILY.to_owned(),
        fontdb: Arc::clone(&FONTS),
        ..usvg::Options::default()
    };
    // The only pictures are data URLs this server embedded; a path is never read.
    options.image_href_resolver.resolve_string = Box::new(|_, _| None);
    let tree = usvg::Tree::from_str(svg, &options).map_err(RasterError::Parse)?;
    let mut pixmap = Pixmap::new(width, height).ok_or(RasterError::Pixmap)?;
    resvg::render(&tree, Transform::identity(), &mut pixmap.as_mut());
    pixmap
        .encode_png()
        .map_err(|err| RasterError::Encode(err.to_string()))
}
