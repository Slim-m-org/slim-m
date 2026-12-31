// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use std::io::Cursor;

use super::*;

#[allow(dead_code)]
#[path = "../../../tests/support/video_files.rs"]
mod files;
use files::{Clip, element, mp4, mp4_of, part, picture_track, sound_track, webm, webm_start};

const PIXEL_WIDTH: u32 = 0xB0;
const PIXEL_HEIGHT: u32 = 0xBA;

/// Counts what is read of a file, and can break.
struct Watched<'a> {
    file: Cursor<&'a [u8]>,
    reads: u32,
    is_broken: bool,
}

impl Read for Watched<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.reads += 1;
        assert!(buf.len() <= 20, "{} bytes at once", buf.len());
        match self.is_broken {
            true => Err(io::Error::other("the disk is broken")),
            false => self.file.read(buf),
        }
    }
}

impl Seek for Watched<'_> {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.file.seek(to)
    }
}

fn look(bytes: &[u8], is_broken: bool) -> io::Result<Option<(u32, u32)>> {
    let mut file = Watched {
        file: Cursor::new(bytes),
        reads: 0,
        is_broken,
    };
    let size = read_size(&mut file, bytes.len() as u64);
    assert!(file.reads <= MAX_READS, "{} reads", file.reads);
    size.map(|size| size.map(|size| (size.width, size.height)))
}

fn shown(bytes: &[u8]) -> Option<(u32, u32)> {
    look(bytes, false).unwrap()
}

#[test]
fn an_mp4_says_its_size_before_or_after_its_pictures() {
    for is_header_last in [false, true] {
        let clip = Clip {
            is_header_last,
            ..Clip::default()
        };
        assert_eq!(shown(&mp4(&clip)), Some((320, 180)), "{is_header_last}");
    }
}

#[test]
fn a_phone_video_stands_upright() {
    assert_eq!(shown(&files::phone_video()), Some((1080, 1920)));
}

#[test]
fn pixels_that_are_not_square_are_made_square() {
    let wide = Clip {
        pixels: (720, 576),
        pixel: Some((64, 45)),
        ..Clip::default()
    };
    assert_eq!(shown(&mp4(&wide)), Some((1024, 576)));
    let turned = Clip {
        is_turned: true,
        ..wide
    };
    assert_eq!(shown(&mp4(&turned)), Some((576, 1024)));
}

#[test]
fn the_place_of_the_track_shapes_a_picture_that_does_not_say() {
    let clip = Clip {
        pixels: (720, 576),
        placed: Some((1024, 576)),
        ..Clip::default()
    };
    assert_eq!(shown(&mp4(&clip)), Some((1024, 576)));
    let half = Clip {
        placed: Some((160, 90)),
        ..Clip::default()
    };
    assert_eq!(shown(&mp4(&half)), Some((320, 180)), "only its shape");
}

#[test]
fn a_sound_file_has_no_size_and_a_switched_off_picture_comes_last() {
    assert_eq!(shown(&mp4_of(&[sound_track()], false)), None);
    let cover = Clip {
        pixels: (600, 600),
        ..Clip::default()
    };
    let (off, on) = (picture_track(&cover, 0), picture_track(&Clip::default(), 1));
    assert_eq!(shown(&mp4_of(&[off.clone(), on], false)), Some((320, 180)));
    assert_eq!(shown(&mp4_of(&[off], false)), Some((600, 600)));
}

#[test]
fn a_box_with_a_long_length_is_stepped_over() {
    let mut bytes = part(b"ftyp", b"isom\0\0\0\0");
    let long = [
        &1u32.to_be_bytes()[..],
        b"mdat",
        &116u64.to_be_bytes(),
        &[9; 100],
    ];
    bytes.extend(long.concat());
    let whole = mp4(&Clip::default());
    let at = whole.windows(4).position(|four| four == b"moov").unwrap() - 4;
    bytes.extend(&whole[at..]);
    assert_eq!(shown(&bytes), Some((320, 180)));
}

#[test]
fn a_webm_says_its_size() {
    let plain = [(PIXEL_WIDTH, 720), (PIXEL_HEIGHT, 576)];
    assert_eq!(shown(&webm(&plain)), Some((720, 576)));
    let stretched = [&plain[..], &[(0x54B0, 1024), (0x54BA, 576)]].concat();
    assert_eq!(shown(&webm(&stretched)), Some((1024, 576)));
    let as_a_ratio = [&plain[..], &[(0x54B0, 16), (0x54BA, 9), (0x54B2, 3)]].concat();
    assert_eq!(shown(&webm(&as_a_ratio)), Some((1024, 576)));
    let cut = [&plain[..], &[(0x54BB, 8), (0x54AA, 8), (0x54CC, 20)]].concat();
    assert_eq!(shown(&webm(&cut)), Some((700, 560)));
}

#[test]
fn a_webm_picture_with_a_quarter_of_a_roll_is_turned() {
    for (roll, size) in [
        (90.0f32, (576, 720)),
        (-90.0, (576, 720)),
        (180.0, (720, 576)),
    ] {
        let video = [
            element(PIXEL_WIDTH, &720u16.to_be_bytes()),
            element(PIXEL_HEIGHT, &576u16.to_be_bytes()),
            element(0x7670, &element(0x7675, &roll.to_be_bytes())),
        ];
        let entry = [element(0x83, &[1]), element(0xE0, &video.concat())];
        let tracks = element(0x1654_AE6B, &element(0xAE, &entry.concat()));
        let bytes = [webm_start(), element(0x1853_8067, &tracks)].concat();
        assert_eq!(shown(&bytes), Some(size), "{roll}");
    }
}

/// A browser that records does not know how long anything will be, and leaves the lengths open.
#[test]
fn a_webm_written_while_it_was_recorded_says_its_size() {
    let open = [&0x1853_8067u32.to_be_bytes()[..], &[0x01], &[0xFF; 7]].concat();
    let tracks = files::webm_track(&[(PIXEL_WIDTH, 320), (PIXEL_HEIGHT, 180)]);
    let cluster = [&0x1F43_B675u32.to_be_bytes()[..], &[0xFF], &[7; 50]].concat();
    let bytes = [webm_start(), open, tracks, cluster].concat();
    assert_eq!(shown(&bytes), Some((320, 180)));
}

#[test]
fn a_webm_with_its_tracks_at_the_end_is_found_through_its_seek_head() {
    let tracks = files::webm_track(&[(PIXEL_WIDTH, 320), (PIXEL_HEIGHT, 180)]);
    let clusters = element(0x1F43_B675, &[7; 40]).repeat(30);
    let head = |place: u32| {
        let seek = [
            element(0x53AB, &0x1654_AE6Bu32.to_be_bytes()),
            element(0x53AC, &place.to_be_bytes()),
        ];
        element(0x114D_9B74, &element(0x4DBB, &seek.concat()))
    };
    let with = |place: u32| {
        let body = [head(place), clusters.clone(), tracks.clone()].concat();
        [webm_start(), element(0x1853_8067, &body)].concat()
    };
    let place = (head(0).len() + clusters.len()) as u32;
    assert_eq!(shown(&with(place)), Some((320, 180)));
    assert_eq!(shown(&with(0)), None, "it points at itself");
    assert_eq!(shown(&with(u32::MAX)), None, "it points past the end");
}

#[test]
fn nonsense_has_no_size_and_ends_soon() {
    let endless = part(b"free", &[]).repeat(20_000);
    let mut huge = part(b"ftyp", b"isom\0\0\0\0");
    huge.extend([&1u32.to_be_bytes()[..], b"mdat", &[0xFF; 8]].concat());
    let nested = (0..300).fold(Vec::new(), |inside, _| part(b"moov", &inside));
    let voids = [webm_start(), element(0xEC, &[]).repeat(20_000)].concat();
    let no_side = mp4(&Clip {
        pixels: (0, 180),
        ..Clip::default()
    });
    let too_wide = mp4(&Clip {
        pixels: (65_535, 2),
        ..Clip::default()
    });
    let too_thin = mp4(&Clip {
        pixel: Some((1, u32::MAX)),
        ..Clip::default()
    });
    let whole = [
        Vec::new(),
        vec![0; 3],
        vec![0; 5000],
        vec![0xFF; 5000],
        0x1A45_DFA3u32.to_be_bytes().to_vec(),
        endless,
        huge,
        nested,
        voids,
        no_side,
        too_wide,
        too_thin,
        webm(&[(PIXEL_WIDTH, 0), (PIXEL_HEIGHT, 5)]),
    ];
    for (which, bytes) in whole.iter().enumerate() {
        assert_eq!(shown(bytes), None, "{which}");
    }
}

/// Each file cut off at every place and with every byte changed: nothing panics or reads on and on.
#[test]
fn a_damaged_file_never_does_harm() {
    let turned = files::phone_video();
    let recorded = webm(&[(PIXEL_WIDTH, 320), (PIXEL_HEIGHT, 180), (0x54B0, 9)]);
    for whole in [turned, recorded] {
        for at in 0..whole.len() {
            shown(&whole[..at]);
            for value in [0, 1, 0x7F, 0x80, 0xFF] {
                let mut changed = whole.clone();
                changed[at] = value;
                shown(&changed);
            }
        }
    }
}

#[test]
fn a_disk_that_fails_is_no_file_without_a_size() {
    let clip = mp4(&Clip::default());
    assert!(look(&clip, true).is_err());
}
