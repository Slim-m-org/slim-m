// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Embedded files that `build.rs` deflates, inflated once on first use to keep the binary small.

use std::io::Read as _;

use flate2::read::ZlibDecoder;

/// The bytes `build.rs` packed under this file name.
macro_rules! packed {
    ($name:literal) => {
        $crate::packed::inflate(include_bytes!(concat!(env!("OUT_DIR"), "/", $name, ".z")))
    };
}

/// [`packed!`] for a text file.
macro_rules! packed_text {
    ($name:literal) => {
        $crate::packed::text($crate::packed::packed!($name))
    };
}

pub(crate) use {packed, packed_text};

pub(crate) fn inflate(packed: &[u8]) -> Vec<u8> {
    let mut bytes = Vec::new();
    ZlibDecoder::new(packed)
        .read_to_end(&mut bytes)
        .expect("build.rs wrote a whole zlib stream");
    bytes
}

pub(crate) fn text(bytes: Vec<u8>) -> String {
    String::from_utf8(bytes).expect("the packed file is UTF-8")
}
