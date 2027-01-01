// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What compressing really takes, held against what is set aside for it.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;

use image::{DynamicImage, ImageBuffer, ImageFormat, Rgb, RgbImage, Rgba};

use super::cost::FIXED_BYTES;
use super::tests::photo;
use super::*;

thread_local! {
    static HELD: Cell<isize> = const { Cell::new(0) };
    static MOST: Cell<isize> = const { Cell::new(0) };
}

/// Counts what each thread holds, on top of the usual allocator.
struct Counting;

fn count(bytes: isize) {
    let _ = HELD.try_with(|held| {
        held.set(held.get() + bytes);
        let _ = MOST.try_with(|most| most.set(most.get().max(held.get())));
    });
}

// SAFETY: every call goes to the system's allocator unchanged.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        count(layout.size() as isize);
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, at: *mut u8, layout: Layout) {
        count(-(layout.size() as isize));
        unsafe { System.dealloc(at, layout) }
    }
}

#[global_allocator]
static COUNTING: Counting = Counting;

fn most_held(work: impl FnOnce()) -> u64 {
    let before = HELD.get();
    MOST.set(before);
    work();
    (MOST.get() - before) as u64
}

fn saved(image: impl Into<DynamicImage>, format: ImageFormat) -> Vec<u8> {
    let mut out = std::io::Cursor::new(Vec::new());
    image.into().write_to(&mut out, format).unwrap();
    out.into_inner()
}

const SIDES: (u32, u32) = (1600, 1000);

/// Noise with 16 bits a colour, which nothing can pack well.
fn deep(alpha: u16) -> ImageBuffer<Rgba<u16>, Vec<u16>> {
    let mut state = 0x9e37_79b9_u32;
    ImageBuffer::from_fn(SIDES.0, SIDES.1, |_, _| {
        let mut next = || {
            state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (state >> 16) as u16
        };
        Rgba([next(), next(), next(), alpha])
    })
}

fn drawn() -> RgbImage {
    RgbImage::from_fn(SIDES.0, SIDES.1, |x, y| {
        let on = (x / 9 + y / 7) % 5 == 0;
        Rgb(if on { [200, 30, 40] } else { [250, 250, 250] })
    })
}

#[test]
fn no_picture_takes_more_memory_than_is_set_aside_for_it() {
    let photo = photo(SIDES.0, SIDES.1);
    let clear = DynamicImage::from(photo.clone()).to_rgba8();
    let mut half_clear = clear.clone();
    half_clear.pixels_mut().for_each(|it| it.0[3] = 90);
    let deep_rgb = DynamicImage::from(deep(u16::MAX)).to_rgb16();
    let flat = ImageBuffer::from_fn(SIDES.0, SIDES.1, |x, y| {
        Rgba([x as u16 / 8, y as u16 / 8, 700, 9000_u16])
    });
    let pictures = [
        (
            "16 bit with transparency",
            saved(deep(9000), ImageFormat::Png),
        ),
        ("16 bit and flat", saved(flat, ImageFormat::Png)),
        ("16 bit, opaque", saved(deep(u16::MAX), ImageFormat::Png)),
        (
            "16 bit without alpha",
            saved(deep_rgb.clone(), ImageFormat::Png),
        ),
        ("16 bit tiff", saved(deep_rgb, ImageFormat::Tiff)),
        ("transparent", saved(half_clear, ImageFormat::Png)),
        ("opaque with alpha", saved(clear, ImageFormat::Png)),
        ("photo png", saved(photo.clone(), ImageFormat::Png)),
        ("photo bmp", saved(photo.clone(), ImageFormat::Bmp)),
        ("photo jpeg", saved(photo, ImageFormat::Jpeg)),
        ("drawn png", saved(drawn(), ImageFormat::Png)),
        ("drawn bmp", saved(drawn(), ImageFormat::Bmp)),
        ("drawn tiff", saved(drawn(), ImageFormat::Tiff)),
    ];
    for (name, bytes) in &pictures {
        let candidate = inspect(Kind::sniff(bytes).unwrap(), bytes).unwrap();
        let policy = Policy {
            extensions: Vec::new(),
            metadata: Metadata::Keep,
        };
        let took = most_held(|| {
            compress(candidate, bytes, &policy, &DEFAULT_SETTINGS);
        });
        let estimate = peak_bytes(candidate, bytes.len() as u64, &DEFAULT_SETTINGS);
        // The source was held before, and most of the fixed part is for other codecs.
        let set_aside = estimate - bytes.len() as u64 - FIXED_BYTES + 2 * 1024 * 1024;
        let per_pixel = |bytes: u64| bytes as f64 / candidate.pixels() as f64;
        println!(
            "{name}: {:.1} of {:.1}",
            per_pixel(took),
            per_pixel(set_aside)
        );
        assert!(took <= set_aside, "{name} took {took} of {set_aside}");
    }
}

#[test]
fn a_long_photo_that_is_scaled_stays_within_its_memory() {
    let source = saved(photo(2300, 4700), ImageFormat::Jpeg);
    let candidate = inspect(Kind::Jpeg, &source).unwrap();
    let took = most_held(|| {
        shrink(candidate, &source, Metadata::Keep);
    });
    let estimate = peak_bytes(candidate, source.len() as u64, &DEFAULT_SETTINGS);
    assert!(
        took <= estimate - source.len() as u64,
        "{took} of {estimate}"
    );
}
