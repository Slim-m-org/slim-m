// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! That a smaller picture has the colours, the text and the size of the one it stands for.

use jpeg_encoder::{ColorType, Encoder};

use super::tests::{contains, jpeg_with, photo, png_bytes};
use super::tests_shrink::{luma_sampling, saved_as, shrunk};
use super::*;

fn crc(bytes: &[u8]) -> u32 {
    let shifted = |rest: u32| (rest >> 1) ^ if rest & 1 == 1 { 0xEDB8_8320 } else { 0 };
    !bytes.iter().fold(u32::MAX, |sum, byte| {
        (0..8).fold(sum ^ u32::from(*byte), |rest, _| shifted(rest))
    })
}

/// A PNG with these chunks right after its header.
fn png_with(png: &[u8], chunks: &[(&[u8; 4], &[u8])]) -> Vec<u8> {
    let mut out = png[..33].to_vec();
    for (name, data) in chunks {
        out.extend_from_slice(&(data.len() as u32).to_be_bytes());
        out.extend_from_slice(&[&name[..], data].concat());
        out.extend_from_slice(&crc(&[&name[..], data].concat()).to_be_bytes());
    }
    out.extend_from_slice(&png[33..]);
    out
}

fn numbers(values: &[u32]) -> Vec<u8> {
    values.iter().flat_map(|it| it.to_be_bytes()).collect()
}

fn packed_or_made_again(source: &[u8], metadata: Metadata) -> Compressed {
    let candidate = inspect(Kind::Png, source).unwrap();
    shrink(candidate, source, metadata).unwrap()
}

#[test]
fn a_png_with_colours_of_its_own_is_only_packed_and_keeps_them() {
    let photo = photo(320, 240);
    let wide = [31270, 32900, 68000, 32000, 26500, 69000, 15000, 6000];
    for (name, data) in [
        (b"gAMA", numbers(&[100_000])),
        (b"cHRM", numbers(&wide)),
        (b"cICP", vec![12, 13, 0, 1]),
        (b"cICP", vec![9, 16, 0, 1]),
    ] {
        let source = png_with(&png_bytes(&photo), &[(name, &data)]);
        for metadata in [
            Metadata::Keep,
            Metadata::RemoveLocation,
            Metadata::RemoveAll,
        ] {
            let made = packed_or_made_again(&source, metadata);
            assert_eq!(made.content_type, "image/png", "{name:?}");
            assert!(contains(&made.bytes, &[&name[..], &data].concat()));
        }
    }
}

#[test]
fn a_png_that_only_says_it_has_the_usual_colours_becomes_a_jpeg() {
    let srgb = [31270, 32900, 64000, 33000, 30000, 60000, 15000, 6000];
    let usual = numbers(&srgb);
    let gamma = numbers(&[45455]);
    let odd = numbers(&[100_000]);
    let chunks: [&[(&[u8; 4], &[u8])]; 3] = [
        &[(b"gAMA", &gamma), (b"cHRM", &usual)],
        &[(b"cICP", &[1, 13, 0, 1])],
        &[(b"sRGB", &[0]), (b"gAMA", &odd)],
    ];
    for chunks in chunks {
        let source = png_with(&png_bytes(&photo(320, 240)), chunks);
        let made = packed_or_made_again(&source, Metadata::Keep);
        assert_eq!(made.content_type, "image/jpeg", "{chunks:?}");
    }
}

#[test]
fn what_a_png_carries_beside_its_picture_stays_when_everything_is_kept() {
    let note = b"parameters\0a red boat, seed 41";
    for name in [b"tEXt", b"prVt"] {
        let source = png_with(&png_bytes(&photo(320, 240)), &[(name, note)]);
        let made = packed_or_made_again(&source, Metadata::Keep);
        assert_eq!(made.content_type, "image/png");
        assert!(contains(&made.bytes, note));
        let made = packed_or_made_again(&source, Metadata::RemoveAll);
        assert_eq!(made.content_type, "image/jpeg");
    }
}

#[test]
fn a_png_with_something_behind_its_end_is_left_alone_when_everything_is_kept() {
    let source = [&png_bytes(&photo(320, 240))[..], b"a second file"].concat();
    assert!(shrunk(&source).is_none());
}

fn jpeg_sampled(across: u8, down: u8) -> Vec<u8> {
    let photo = photo(320, 240);
    let mut out = Vec::new();
    let mut encoder = Encoder::new(&mut out, 98);
    encoder.set_sampling_factor(SamplingFactor::from_factors(across, down).unwrap());
    encoder
        .encode(photo.as_raw(), 320, 240, ColorType::Rgb)
        .unwrap();
    out
}

#[test]
fn a_jpeg_keeps_the_colour_resolution_it_came_with() {
    for (across, down) in [(1, 1), (2, 1), (1, 2), (2, 2)] {
        let made = shrunk(&jpeg_sampled(across, down)).unwrap();
        assert_eq!(luma_sampling(&made.bytes), (across, down));
    }
}

#[test]
fn a_long_or_wide_picture_stays_large_enough_to_read() {
    let photo = |w, h| {
        let made = photo(w, h);
        [
            jpeg_with(&made, 98, None),
            saved_as(&made, image::ImageFormat::Bmp),
        ]
    };
    for ((w, h), wanted) in [
        ((300, 9000), (300, 9000)),
        ((5120, 900), (5120, 900)),
        ((2200, 4400), (2160, 4320)),
    ] {
        for source in photo(w, h) {
            let candidate = inspect(Kind::sniff(&source).unwrap(), &source).unwrap();
            let made = shrink(candidate, &source, Metadata::Keep).unwrap();
            let size = image::load_from_memory(&made.bytes).unwrap();
            assert_eq!((size.width(), size.height()), wanted);
            assert!(is_whole(candidate, &made.bytes));
        }
    }
}

#[test]
fn a_packed_png_larger_than_any_jpeg_gets_is_whole_at_its_own_size() {
    let drawn = image::RgbImage::from_fn(4200, 2200, |x, y| {
        image::Rgb(if (x / 9 + y / 7) % 5 == 0 {
            [200, 30, 40]
        } else {
            [250; 3]
        })
    });
    let source = png_bytes(&drawn);
    let candidate = inspect(Kind::Png, &source).unwrap();
    let made = shrink(candidate, &source, Metadata::Keep).unwrap();
    assert_eq!(made.content_type, "image/png");
    assert!(is_whole(candidate, &made.bytes));
}

/// Dark, soft and with a little grain, as a night sky in a game is.
fn night() -> image::RgbImage {
    let mut state = 7u32;
    image::RgbImage::from_fn(960, 540, |x, y| {
        let light = 8.0 + x as f32 / 30.0 + y as f32 / 54.0;
        let mut grain = || {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (state >> 24) as f32 / 255.0
        };
        let mut shade = |of: f32| (light * of + grain()) as u8;
        image::Rgb([shade(0.6), shade(0.8), shade(1.3)])
    })
}

#[test]
fn a_dark_gradient_gets_finer_steps_than_other_pictures() {
    let source = png_bytes(&night());
    let made = shrunk(&source).unwrap();
    assert_eq!(made.content_type, "image/jpeg");
    let plain = Settings {
        smooth_quality: DEFAULT_SETTINGS.quality,
        ..DEFAULT_SETTINGS
    };
    let policy = Policy {
        extensions: Vec::new(),
        metadata: Metadata::Keep,
    };
    let candidate = inspect(Kind::Png, &source).unwrap();
    let coarse = convert(candidate, &source, &policy, &plain).unwrap();
    // How far each patch of 16 pixels a side is from the average it should have.
    let off = |bytes: &[u8]| {
        let (made, wanted) = (image::load_from_memory(bytes).unwrap().to_rgb8(), night());
        let mut worst = 0.0_f64;
        for (x, y) in (0..60).flat_map(|x| (0..33).map(move |y| (x * 16, y * 16))) {
            let mean = |of: &image::RgbImage| {
                let sum = |dx: u32, dy: u32| of.get_pixel(x + dx, y + dy).0.map(u32::from)[1];
                let all = (0..16).flat_map(|dx| (0..16).map(move |dy| (dx, dy)));
                f64::from(all.map(|(dx, dy)| sum(dx, dy)).sum::<u32>()) / 256.0
            };
            worst = worst.max((mean(&made) - mean(&wanted)).abs());
        }
        worst
    };
    let (fine, coarse_off) = (off(&made.bytes), off(&coarse.bytes));
    println!(
        "{fine:.2} instead of {coarse_off:.2}, {} and {} of {} bytes",
        made.bytes.len(),
        coarse.bytes.len(),
        source.len()
    );
    assert!(fine < coarse_off);
    assert!(made.bytes.len() > coarse.bytes.len());
}

#[test]
fn the_pixels_reach_the_encoder_as_its_own_way_would_bring_them() {
    let photo = image::DynamicImage::ImageRgb8(night());
    for (picture, color) in [
        (photo.grayscale(), ColorType::Luma),
        (photo, ColorType::Rgb),
    ] {
        let size = (picture.width() as u16, picture.height() as u16);
        let mut theirs = Vec::new();
        let mut encoder = Encoder::new(&mut theirs, DEFAULT_SETTINGS.quality);
        encoder.set_sampling_factor(DEFAULT_SETTINGS.sampling);
        encoder.set_progressive(true);
        encoder.set_optimized_huffman_tables(true);
        let tables = jpeg_encoder::QuantizationTableType::CustomMsSsim;
        encoder.set_quantization_tables(tables.clone(), tables);
        let pixels = picture.as_bytes();
        encoder.encode(pixels, size.0, size.1, color).unwrap();

        let settings = Settings {
            smooth_quality: DEFAULT_SETTINGS.quality,
            ..DEFAULT_SETTINGS
        };
        let decoded = decode::Decoded {
            image: picture,
            icc: None,
            exif: None,
            xmp: None,
            orientation: 1,
        };
        let ours = jpeg_out::encode(decoded, Metadata::Keep, &settings).unwrap();
        assert!(ours == theirs, "{} and {} bytes", ours.len(), theirs.len());
    }
}
