// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use super::tests::run;
use super::{Compressed, Kind, Metadata, container_strip, exif};

const DESCRIPTION: &[u8] = b"DESCMARKER1\0";
const ARTIST: &[u8] = b"ARTISTMARK1\0";
const LATITUDE: [u8; 24] = [0x37; 24];

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

struct Writer {
    little: bool,
    out: Vec<u8>,
}

impl Writer {
    fn new(little: bool) -> Self {
        let out = if little {
            b"II\x2a\0\x08\0\0\0".to_vec()
        } else {
            b"MM\0\x2a\0\0\0\x08".to_vec()
        };
        Self { little, out }
    }

    fn u16(&mut self, v: u16) {
        let b = if self.little {
            v.to_le_bytes()
        } else {
            v.to_be_bytes()
        };
        self.out.extend_from_slice(&b);
    }

    fn u32(&mut self, v: u32) {
        let b = if self.little {
            v.to_le_bytes()
        } else {
            v.to_be_bytes()
        };
        self.out.extend_from_slice(&b);
    }

    fn ifd(&mut self, entries: &[(u16, u16, u32, u32)], next: u32) {
        self.u16(entries.len() as u16);
        for (tag, kind, count, value) in entries {
            self.u16(*tag);
            self.u16(*kind);
            self.u32(*count);
            if *kind == 3 && *count == 1 {
                self.u16(*value as u16);
                self.u16(0);
            } else {
                self.u32(*value);
            }
        }
        self.u32(next);
    }
}

/// IFD0 holds only an orientation; IFD1 holds a description, an artist and a GPS block, and links on to `ifd1_next`.
fn multi_ifd(little: bool, ifd1_next: u32) -> Vec<u8> {
    let mut w = Writer::new(little);
    w.ifd(&[(0x0100, 4, 1, 64), (0x0112, 3, 1, 6)], 38);
    w.ifd(
        &[
            (0x010E, 2, 12, 110),
            (0x013B, 2, 12, 122),
            (0x8825, 4, 1, 80),
        ],
        ifd1_next,
    );
    w.ifd(&[(0x0001, 2, 2, 0x4E00_0000), (0x0002, 5, 3, 134)], 0);
    assert_eq!(w.out.len(), 110);
    w.out.extend_from_slice(DESCRIPTION);
    w.out.extend_from_slice(ARTIST);
    w.out.extend_from_slice(&LATITUDE);
    w.out
}

#[test]
fn a_gps_block_on_a_later_tiff_page_is_blanked_under_remove_location() {
    for little in [true, false] {
        let source = multi_ifd(little, 0);
        let stripped =
            container_strip::strip(Kind::Tiff, &source, Metadata::RemoveLocation).unwrap();
        assert!(!contains(&stripped, &LATITUDE), "little={little}");
        assert!(contains(&stripped, DESCRIPTION), "little={little}");
        assert_eq!(exif::orientation(&stripped), Some(6));
    }
}

#[test]
fn descriptive_tags_and_gps_on_a_later_tiff_page_are_blanked_under_remove_all() {
    for little in [true, false] {
        let source = multi_ifd(little, 0);
        let stripped = container_strip::strip(Kind::Tiff, &source, Metadata::RemoveAll).unwrap();
        for marker in [DESCRIPTION, ARTIST, &LATITUDE[..]] {
            assert!(!contains(&stripped, marker), "little={little}");
        }
        assert_eq!(exif::orientation(&stripped), Some(6));
        assert!(container_strip::strip(Kind::Tiff, &stripped, Metadata::RemoveAll).is_none());
    }
}

#[test]
fn a_cyclic_tiff_chain_is_walked_once_and_still_blanked() {
    for next in [8, 38] {
        let source = multi_ifd(true, next);
        let stripped = container_strip::strip(Kind::Tiff, &source, Metadata::RemoveAll).unwrap();
        assert!(!contains(&stripped, ARTIST), "next={next}");
        assert!(!contains(&stripped, &LATITUDE), "next={next}");
    }
}

#[test]
fn a_very_long_tiff_chain_is_cut_off_instead_of_followed_forever() {
    let mut w = Writer::new(true);
    for i in 0..200u32 {
        w.ifd(&[(0x0100, 4, 1, 1)], 8 + (i + 1) * 18);
    }
    assert!(exif::metadata_ranges(&w.out).is_some());
}

#[test]
fn an_unreadable_gps_ifd_does_not_stop_the_camera_tags_being_blanked() {
    for little in [true, false] {
        let mut w = Writer::new(little);
        w.ifd(
            &[
                (0x010E, 2, 12, 50),
                (0x010F, 2, 12, 62),
                (0x8825, 4, 1, 0x00FF_FF00),
            ],
            0,
        );
        assert_eq!(w.out.len(), 50);
        w.out.extend_from_slice(DESCRIPTION);
        w.out.extend_from_slice(ARTIST);
        let stripped = container_strip::strip(Kind::Tiff, &w.out, Metadata::RemoveAll).unwrap();
        assert!(!contains(&stripped, DESCRIPTION), "little={little}");
        assert!(!contains(&stripped, ARTIST), "little={little}");
        assert!(container_strip::strip(Kind::Tiff, &w.out, Metadata::RemoveLocation).is_none());
    }
}

/// A 64 by 48 RGB TIFF whose orientation tag says to rotate it a quarter turn.
fn rotated_tiff(pixel: impl Fn(u32, u32) -> [u8; 3]) -> Vec<u8> {
    let mut w = Writer::new(true);
    w.ifd(
        &[
            (0x0100, 4, 1, 64),
            (0x0101, 4, 1, 48),
            (0x0102, 3, 3, 134),
            (0x0103, 3, 1, 1),
            (0x0106, 3, 1, 2),
            (0x0111, 4, 1, 140),
            (0x0112, 3, 1, 6),
            (0x0115, 3, 1, 3),
            (0x0116, 4, 1, 48),
            (0x0117, 4, 1, 64 * 48 * 3),
        ],
        0,
    );
    for bits in [8u16, 8, 8] {
        w.u16(bits);
    }
    for y in 0..48 {
        for x in 0..64 {
            w.out.extend_from_slice(&pixel(x, y));
        }
    }
    w.out
}

fn output_size(out: &Compressed) -> (u32, u32) {
    let image = image::load_from_memory(&out.bytes).unwrap();
    (image.width(), image.height())
}

#[test]
fn a_rotated_tiff_photo_is_stored_upright_as_a_jpeg() {
    let photo = rotated_tiff(|x, y| {
        let n = x.wrapping_mul(2654435761) ^ y.wrapping_mul(40503);
        [n as u8, (n >> 8) as u8, (n >> 16) as u8]
    });
    let out = run(&photo, Metadata::RemoveLocation).unwrap();
    assert_eq!(out.content_type, "image/jpeg");
    assert_eq!(output_size(&out), (48, 64));
}

#[test]
fn a_rotated_tiff_graphic_is_stored_upright_as_a_png() {
    let graphic = rotated_tiff(|x, _| if x < 32 { [255, 0, 0] } else { [0, 0, 255] });
    let out = run(&graphic, Metadata::RemoveAll).unwrap();
    assert_eq!(out.content_type, "image/png");
    assert_eq!(output_size(&out), (48, 64));
}

#[test]
fn many_pointers_to_one_gps_ifd_walk_it_once() {
    let mut w = Writer::new(true);
    w.ifd(&[(0x8825, 4, 1, 6158); 512], 0);
    w.ifd(&[(0x0001, 1, 5000, 0); 512], 0);
    w.out.resize(12_308 + 5_000, 0);
    let ranges = exif::location_ranges(&w.out).unwrap();
    assert!(ranges.len() < 10, "{}", ranges.len());
    assert!(container_strip::strip(Kind::Tiff, &w.out, Metadata::RemoveLocation).is_some());
}

#[test]
fn entries_that_overlap_one_value_are_not_copied_once_each_into_a_rebuilt_block() {
    let mut w = Writer::new(true);
    w.ifd(&[(0x0100, 1, 5000, 0); 512], 0);
    w.out.resize(10_000, 0);
    assert!(exif::without_location(&w.out, rewrite()).is_none());
}

fn rewrite() -> exif::Rewrite {
    exif::Rewrite {
        orientation: None,
        dimensions: None,
    }
}

#[test]
fn one_unreadable_entry_does_not_cost_the_rest_of_the_block() {
    let mut w = Writer::new(true);
    w.ifd(
        &[
            (0x0110, 2, 9, 50),
            (0x013B, 2, 900_000, 60),
            (0x8825, 4, 1, 100),
        ],
        0,
    );
    w.out.extend_from_slice(b"Camera X\0");
    w.out.resize(400, 0);
    let rebuilt = exif::without_location(&w.out, rewrite()).expect("the readable entries are kept");
    assert!(contains(&rebuilt, b"Camera X\0"));
}
