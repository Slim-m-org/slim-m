// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Small video files made by hand: whole headers with next to no pictures in them.

/// What an MP4 file says about its picture.
pub struct Clip {
    pub pixels: (u16, u16),
    /// Where the track places it, when not at its own size.
    pub placed: Option<(u16, u16)>,
    /// The shape of one pixel.
    pub pixel: Option<(u32, u32)>,
    /// Held upright by a phone, so to be turned by a quarter.
    pub is_turned: bool,
    /// Written after the pictures, as a recorder does that cannot know it before.
    pub is_header_last: bool,
}

impl Default for Clip {
    fn default() -> Self {
        Self {
            pixels: (320, 180),
            placed: None,
            pixel: None,
            is_turned: false,
            is_header_last: false,
        }
    }
}

/// One box of an MP4 file.
pub fn part(kind: &[u8; 4], content: &[u8]) -> Vec<u8> {
    let size = (content.len() as u32 + 8).to_be_bytes();
    [&size, &kind[..], content].concat()
}

fn numbers(all: &[u32]) -> Vec<u8> {
    all.iter().flat_map(|one| one.to_be_bytes()).collect()
}

fn matrix(is_turned: bool) -> Vec<u8> {
    const ONE: u32 = 1 << 16;
    let turn = match is_turned {
        true => [0, ONE, 0, ONE.wrapping_neg(), 0, 0],
        false => [ONE, 0, 0, 0, ONE, 0],
    };
    [numbers(&turn), numbers(&[1080 * ONE, 0, 1 << 30])].concat()
}

/// A track of the kind `handler`, with `entry` as the only thing that tells of its samples.
fn track(handler: &[u8; 4], head: &[u8], entry: &[u8]) -> Vec<u8> {
    let kind = [&[0; 8], &handler[..], &[0; 13]].concat();
    let samples = part(b"stsd", &[&numbers(&[0, 1]), entry].concat());
    let media = [
        part(b"mdhd", &[0; 24]),
        part(b"hdlr", &kind),
        part(b"minf", &part(b"stbl", &samples)),
    ];
    let all = [part(b"tkhd", head), part(b"mdia", &media.concat())];
    part(b"trak", &all.concat())
}

pub fn sound_track() -> Vec<u8> {
    let head = [numbers(&[1]), vec![0; 80]].concat();
    track(b"soun", &head, &part(b"mp4a", &[0; 28]))
}

/// The track of `clip`, `flags` telling whether it is switched on.
pub fn picture_track(clip: &Clip, flags: u32) -> Vec<u8> {
    let (width, height) = clip.placed.unwrap_or(clip.pixels);
    let head = [
        numbers(&[flags, 0, 0, 1, 0, 0]),
        vec![0; 16],
        matrix(clip.is_turned),
        numbers(&[u32::from(width) << 16, u32::from(height) << 16]),
    ];
    let mut entry = vec![0; 78];
    entry[24..26].copy_from_slice(&clip.pixels.0.to_be_bytes());
    entry[26..28].copy_from_slice(&clip.pixels.1.to_be_bytes());
    entry.extend(part(b"avcC", &[1, 100, 0, 31]));
    if let Some((across, down)) = clip.pixel {
        entry.extend(part(b"pasp", &numbers(&[across, down])));
    }
    track(b"vide", &head.concat(), &part(b"avc1", &entry))
}

/// A whole file of these tracks.
pub fn mp4_of(tracks: &[Vec<u8>], is_header_last: bool) -> Vec<u8> {
    let head = [vec![0; 36], matrix(false), vec![0; 28]].concat();
    let movie = part(b"moov", &[part(b"mvhd", &head), tracks.concat()].concat());
    let pictures = [part(b"free", &[]), part(b"mdat", &[7; 200])].concat();
    let body = match is_header_last {
        true => [pictures, movie],
        false => [movie, pictures],
    };
    [part(b"ftyp", b"isom\0\0\x02\0isomavc1"), body.concat()].concat()
}

pub fn mp4(clip: &Clip) -> Vec<u8> {
    let tracks = [sound_track(), picture_track(clip, 3)];
    mp4_of(&tracks, clip.is_header_last)
}

/// As a phone records it: lying down, with a note to turn it. It is shown at 1080 by 1920.
pub fn phone_video() -> Vec<u8> {
    mp4(&Clip {
        pixels: (1920, 1080),
        is_turned: true,
        is_header_last: true,
        ..Clip::default()
    })
}

/// One element of a WebM file, its length written in two bytes.
pub fn element(id: u32, content: &[u8]) -> Vec<u8> {
    let length = (content.len() as u16 | 0x4000).to_be_bytes();
    [&name(id), &length[..], content].concat()
}

fn name(id: u32) -> Vec<u8> {
    let bytes = id.to_be_bytes().into_iter();
    bytes.skip_while(|byte| *byte == 0).collect()
}

/// A track of a WebM file that holds `about` in its video element.
pub fn webm_track(about: &[(u32, u16)]) -> Vec<u8> {
    let about = about
        .iter()
        .flat_map(|(id, value)| element(*id, &value.to_be_bytes()));
    let video = element(0xE0, &about.collect::<Vec<u8>>());
    let sound = element(0xAE, &element(0x83, &[2]));
    let picture = element(0xAE, &[element(0x83, &[1]), video].concat());
    element(0x1654_AE6B, &[sound, picture].concat())
}

pub fn webm_start() -> Vec<u8> {
    element(0x1A45_DFA3, &element(0x4282, b"webm"))
}

/// A whole WebM file, `about` as pairs of an element's id and its value.
pub fn webm(about: &[(u32, u16)]) -> Vec<u8> {
    let pictures = element(0x1F43_B675, &[7; 200]);
    let body = [element(0xEC, &[0; 9]), webm_track(about), pictures];
    [webm_start(), element(0x1853_8067, &body.concat())].concat()
}
