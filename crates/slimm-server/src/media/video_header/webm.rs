// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The size of a video in a WebM or Matroska file (RFC 9559).

use std::io::{Read, Seek};

use super::{Header, Stop, VideoSize, Walked};

pub(super) const MAGIC: [u8; 4] = EBML.to_be_bytes();

const EBML: u32 = 0x1A45_DFA3;
const SEGMENT: u32 = 0x1853_8067;
const SEEK_HEAD: u32 = 0x114D_9B74;
const SEEK: u32 = 0x4DBB;
const SEEK_ID: u32 = 0x53AB;
const SEEK_POSITION: u32 = 0x53AC;
const CLUSTER: u32 = 0x1F43_B675;
const TRACKS: u32 = 0x1654_AE6B;
const TRACK_ENTRY: u32 = 0xAE;
const TRACK_TYPE: u32 = 0x83;
const VIDEO: u32 = 0xE0;
const PIXEL_WIDTH: u32 = 0xB0;
const PIXEL_HEIGHT: u32 = 0xBA;
const CROP_BOTTOM: u32 = 0x54AA;
const CROP_TOP: u32 = 0x54BB;
const CROP_LEFT: u32 = 0x54CC;
const CROP_RIGHT: u32 = 0x54DD;
const DISPLAY_WIDTH: u32 = 0x54B0;
const DISPLAY_HEIGHT: u32 = 0x54BA;
const DISPLAY_UNIT: u32 = 0x54B2;
const PROJECTION: u32 = 0x7670;
const PROJECTION_TYPE: u32 = 0x7671;
const POSE_ROLL: u32 = 0x7675;

/// The kind of track that holds pictures.
const PICTURES: u64 = 1;
/// The unit of a display size that means nothing.
const UNIT_UNKNOWN: u64 = 4;

struct Element {
    id: u32,
    start: u64,
    end: u64,
}

pub(super) fn size<F: Read + Seek>(header: &mut Header<'_, F>) -> Walked<Option<VideoSize>> {
    let end = header.len;
    let mut at = 0;
    while let Some(element) = next(header, at, end)? {
        if element.id == SEGMENT {
            return segment(header, &element);
        }
        at = element.end;
    }
    Ok(None)
}

/// The tracks come before the first cluster, or where the seek head says; no cluster is walked.
fn segment<F: Read + Seek>(
    header: &mut Header<'_, F>,
    segment: &Element,
) -> Walked<Option<VideoSize>> {
    let (mut at, mut elsewhere) = (segment.start, None);
    while let Some(element) = next(header, at, segment.end)? {
        match element.id {
            TRACKS => return tracks(header, &element),
            SEEK_HEAD if elsewhere.is_none() => elsewhere = tracks_place(header, &element)?,
            CLUSTER => break,
            _ => {}
        }
        at = element.end;
    }
    let Some(place) = elsewhere else {
        return Ok(None);
    };
    let at = segment.start.checked_add(place).ok_or(Stop::Nonsense)?;
    match next(header, at, segment.end)? {
        Some(element) if element.id == TRACKS => tracks(header, &element),
        _ => Ok(None),
    }
}

/// Where a seek head says the tracks are, counted from the start of the segment.
fn tracks_place<F: Read + Seek>(
    header: &mut Header<'_, F>,
    seek_head: &Element,
) -> Walked<Option<u64>> {
    let mut at = seek_head.start;
    while let Some(seek) = next(header, at, seek_head.end)? {
        at = seek.end;
        if seek.id != SEEK {
            continue;
        }
        let (mut inside, mut id, mut place) = (seek.start, 0, None);
        while let Some(element) = next(header, inside, seek.end)? {
            match element.id {
                SEEK_ID => id = number(header, &element)?,
                SEEK_POSITION => place = Some(number(header, &element)?),
                _ => {}
            }
            inside = element.end;
        }
        if id == u64::from(TRACKS) {
            return Ok(place);
        }
    }
    Ok(None)
}

fn tracks<F: Read + Seek>(
    header: &mut Header<'_, F>,
    tracks: &Element,
) -> Walked<Option<VideoSize>> {
    let mut at = tracks.start;
    while let Some(entry) = next(header, at, tracks.end)? {
        at = entry.end;
        if entry.id != TRACK_ENTRY {
            continue;
        }
        let (mut inside, mut kind, mut video) = (entry.start, 0, None);
        while let Some(element) = next(header, inside, entry.end)? {
            inside = element.end;
            match element.id {
                TRACK_TYPE => kind = number(header, &element)?,
                VIDEO => video = Some(element),
                _ => {}
            }
        }
        if let Some(video) = video.filter(|_| kind == PICTURES) {
            return picture(header, &video);
        }
    }
    Ok(None)
}

fn picture<F: Read + Seek>(
    header: &mut Header<'_, F>,
    video: &Element,
) -> Walked<Option<VideoSize>> {
    let (mut width, mut height, mut cut_across, mut cut_down) = (0, 0, 0u64, 0u64);
    let (mut shown_width, mut shown_height, mut unit, mut turned) = (None, None, 0, false);
    let mut at = video.start;
    while let Some(element) = next(header, at, video.end)? {
        at = element.end;
        match element.id {
            PIXEL_WIDTH => width = number(header, &element)?,
            PIXEL_HEIGHT => height = number(header, &element)?,
            CROP_LEFT | CROP_RIGHT => {
                cut_across = cut_across.saturating_add(number(header, &element)?);
            }
            CROP_TOP | CROP_BOTTOM => {
                cut_down = cut_down.saturating_add(number(header, &element)?);
            }
            DISPLAY_WIDTH => shown_width = Some(number(header, &element)?),
            DISPLAY_HEIGHT => shown_height = Some(number(header, &element)?),
            DISPLAY_UNIT => unit = number(header, &element)?,
            PROJECTION => turned = is_on_its_side(header, &element)?,
            _ => {}
        }
    }
    let (width, height) = (
        width.saturating_sub(cut_across),
        height.saturating_sub(cut_down),
    );
    // Whatever the unit, only the shape of the display size matters, as players read it.
    let known = |side: Option<u64>| side.filter(|side| *side > 0 && unit != UNIT_UNKNOWN);
    let (across, down) = (
        known(shown_width).unwrap_or(width),
        known(shown_height).unwrap_or(height),
    );
    let across = across.checked_mul(height).ok_or(Stop::Nonsense)?;
    let down = down.checked_mul(width).ok_or(Stop::Nonsense)?;
    Ok(VideoSize::shown((width, height), (across, down), turned))
}

/// Whether a flat picture is to be turned by a quarter, which is how Matroska says it.
fn is_on_its_side<F: Read + Seek>(
    header: &mut Header<'_, F>,
    projection: &Element,
) -> Walked<bool> {
    let (mut at, mut kind, mut roll) = (projection.start, 0, 0.0f64);
    while let Some(element) = next(header, at, projection.end)? {
        at = element.end;
        match (element.id, element.end - element.start) {
            (PROJECTION_TYPE, _) => kind = number(header, &element)?,
            (POSE_ROLL, 4) => roll = f32::from_be_bytes(header.read(element.start)?).into(),
            (POSE_ROLL, 8) => roll = f64::from_be_bytes(header.read(element.start)?),
            _ => {}
        }
    }
    let (across, up) = roll.to_radians().sin_cos();
    Ok(kind == 0 && across.abs() > up.abs())
}

/// The element at `at`, inside something that ends at `end`.
fn next<F: Read + Seek>(header: &mut Header<'_, F>, at: u64, end: u64) -> Walked<Option<Element>> {
    if at >= end {
        return Ok(None);
    }
    let (bytes, found) = header.peek::<12>(at)?;
    let bytes = &bytes[..found];
    let id_len = length(bytes, 4)?;
    let size_len = length(&bytes[id_len..], 8)?;
    let id = whole(&bytes[..id_len]) as u32;
    let marked = whole(&bytes[id_len..id_len + size_len]);
    // The leading one of a length only tells how long the length is; all ones mean "unknown".
    let most = (1u64 << (7 * size_len)) - 1;
    let size = marked & most;
    let start = at + (id_len + size_len) as u64;
    let said = start.checked_add(size).ok_or(Stop::Nonsense)?;
    // A file written while it was recorded leaves these open, and a cut one names its old length.
    let element_end = match size == most || matches!(id, SEGMENT | CLUSTER) {
        true => said.min(end),
        false => said,
    };
    if start > end || element_end > end {
        return Err(Stop::Nonsense);
    }
    Ok(Some(Element {
        id,
        start,
        end: element_end,
    }))
}

/// How many bytes the number at the start of `bytes` takes, by its leading zeros.
fn length(bytes: &[u8], most: usize) -> Walked<usize> {
    let length = bytes.first().ok_or(Stop::Nonsense)?.leading_zeros() as usize + 1;
    match length <= most && length <= bytes.len() {
        true => Ok(length),
        false => Err(Stop::Nonsense),
    }
}

fn number<F: Read + Seek>(header: &mut Header<'_, F>, element: &Element) -> Walked<u64> {
    let size = element.end - element.start;
    if size > 8 {
        return Err(Stop::Nonsense);
    }
    let (bytes, found) = header.peek::<8>(element.start)?;
    Ok(whole(&bytes[..found.min(size as usize)]))
}

fn whole(bytes: &[u8]) -> u64 {
    bytes
        .iter()
        .fold(0, |whole, byte| whole << 8 | u64::from(*byte))
}
