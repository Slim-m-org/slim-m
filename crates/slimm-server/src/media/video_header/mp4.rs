// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The size of a video in an MP4 or QuickTime file (ISO 14496-12), whose `moov` box may come
//! before the pictures or after them.

use std::io::{Read, Seek};

use super::{Header, Stop, VideoSize, Walked};

/// A box's name and where its content lies.
struct Part {
    kind: [u8; 4],
    start: u64,
    end: u64,
}

/// The four numbers of a matrix that turn a picture; the rest only move it.
type Turn = [f64; 4];

const UPRIGHT: Turn = [1.0, 0.0, 0.0, 1.0];
/// Where a sample entry's own boxes begin, after its fixed fields.
const SAMPLE_ENTRY: u64 = 78;

pub(super) fn size<F: Read + Seek>(header: &mut Header<'_, F>) -> Walked<Option<VideoSize>> {
    let file = Part {
        kind: *b"file",
        start: 0,
        end: header.len,
    };
    let Some(movie) = child(header, &file, b"moov")? else {
        return Ok(None);
    };
    let (mut at, mut turn, mut switched_off) = (movie.start, UPRIGHT, None);
    while let Some(part) = next(header, at, movie.end)? {
        match &part.kind {
            b"mvhd" => turn = matrix(header, &part, [36, 48])?,
            b"trak" => match track(header, &part, turn)? {
                Some((size, true)) => return Ok(Some(size)),
                Some((size, false)) => switched_off = switched_off.or(Some(size)),
                None => {}
            },
            _ => {}
        }
        at = part.end;
    }
    Ok(switched_off)
}

/// The size of a video track and whether it is switched on; `None` for sound and the like.
fn track<F: Read + Seek>(
    header: &mut Header<'_, F>,
    track: &Part,
    movie_turn: Turn,
) -> Walked<Option<(VideoSize, bool)>> {
    let Some(media) = child(header, track, b"mdia")? else {
        return Ok(None);
    };
    let Some(handler) = child(header, &media, b"hdlr")? else {
        return Ok(None);
    };
    if header.read::<4>(handler.start + 8)? != *b"vide" {
        return Ok(None);
    }
    let about = child(header, track, b"tkhd")?.ok_or(Stop::Nonsense)?;
    let [version, _, _, flags] = header.read(about.start)?;
    let [a, b, c, d] = matrix(header, &about, [40, 52])?;
    let sides = header.read::<8>(about.start + if version == 1 { 88 } else { 76 })?;
    let placed = (be32(&sides, 0), be32(&sides, 4));

    let (coded, pixel) = sample(header, &media)?;
    let known = |(across, down): (u64, u64)| (across > 0 && down > 0).then_some((across, down));
    // A picture without a pixel shape is stretched to the place its track gives it, as players do.
    let shape = known(pixel).or_else(|| {
        let (across, down) = known(placed)?;
        Some((across * coded.1, down * coded.0))
    });
    let [e, f, g, h] = movie_turn;
    let (a, b, c, d) = (a * e + b * g, a * f + b * h, c * e + d * g, c * f + d * h);
    let turned = b.abs() > a.abs() && c.abs() > d.abs();
    let size = VideoSize::shown(coded, shape.unwrap_or((1, 1)), turned);
    Ok(size.map(|size| (size, flags & 1 == 1)))
}

/// The pixels of the first kind of picture a track holds, and the shape of one pixel (0 by 0 when
/// the file does not say).
fn sample<F: Read + Seek>(
    header: &mut Header<'_, F>,
    media: &Part,
) -> Walked<((u64, u64), (u64, u64))> {
    let mut place = child(header, media, b"minf")?.ok_or(Stop::Nonsense)?;
    for kind in [b"stbl", b"stsd"] {
        place = child(header, &place, kind)?.ok_or(Stop::Nonsense)?;
    }
    let entry = next(header, place.start + 8, place.end)?.ok_or(Stop::Nonsense)?;
    let sides = header.read::<4>(entry.start + 24)?;
    let coded = (be16(&sides, 0), be16(&sides, 2));
    let inside = Part {
        start: entry.start + SAMPLE_ENTRY,
        ..entry
    };
    let pixel = match child(header, &inside, b"pasp")? {
        Some(shape) => header.read::<8>(shape.start)?,
        None => [0; 8],
    };
    Ok((coded, (be32(&pixel, 0), be32(&pixel, 4))))
}

/// The matrix of a `mvhd` or `tkhd` box, `places` bytes in for its short and its long form. An
/// empty one, as some programs write, turns nothing.
fn matrix<F: Read + Seek>(
    header: &mut Header<'_, F>,
    part: &Part,
    places: [u64; 2],
) -> Walked<Turn> {
    let [version] = header.read(part.start)?;
    let bytes = header.read::<20>(part.start + places[usize::from(version == 1)])?;
    let number = |at| f64::from(be32(&bytes, at) as u32 as i32);
    let turn = [number(0), number(4), number(12), number(16)];
    Ok(match turn == [0.0; 4] {
        true => UPRIGHT,
        false => turn,
    })
}

fn child<F: Read + Seek>(
    header: &mut Header<'_, F>,
    parent: &Part,
    kind: &[u8; 4],
) -> Walked<Option<Part>> {
    let mut at = parent.start;
    while let Some(part) = next(header, at, parent.end)? {
        if part.kind == *kind {
            return Ok(Some(part));
        }
        at = part.end;
    }
    Ok(None)
}

/// The box at `at`, inside something that ends at `end`.
fn next<F: Read + Seek>(header: &mut Header<'_, F>, at: u64, end: u64) -> Walked<Option<Part>> {
    if end.saturating_sub(at) < 8 {
        return Ok(None);
    }
    let head = header.read::<8>(at)?;
    let (start, part_end) = match be32(&head, 0) {
        0 => (at + 8, end),
        1 => {
            let size = u64::from_be_bytes(header.read(at + 8)?);
            (at + 16, at.checked_add(size).ok_or(Stop::Nonsense)?)
        }
        size => (at + 8, at + size),
    };
    if part_end < start || part_end > end {
        return Err(Stop::Nonsense);
    }
    Ok(Some(Part {
        kind: [head[4], head[5], head[6], head[7]],
        start,
        end: part_end,
    }))
}

fn be16(bytes: &[u8], at: usize) -> u64 {
    u64::from(bytes[at]) << 8 | u64::from(bytes[at + 1])
}

fn be32(bytes: &[u8], at: usize) -> u64 {
    be16(bytes, at) << 16 | be16(bytes, at + 2)
}
