// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Removes the location from a HEIC at the container level.
//!
//! The EXIF and XMP items are overwritten where they sit, so the file keeps its
//! length and every offset in `iloc` stays true; no pixel is decoded.

use std::collections::HashMap;

use super::Metadata;
use super::container_strip::{cleaned_exif, exif_needs_work};
use super::exif;
use crate::arrange::Arrange as _;

const HEADER: usize = 8;

/// The file with its EXIF rebuilt without a position and its XMP blanked, or `None` when it holds neither to change.
///
/// EXIF items are rebuilt while their lengths add up to no more than the file; the rest are zeroed, as is every XMP item, once per merged range.
pub fn strip(bytes: &[u8], policy: Metadata) -> Option<Vec<u8>> {
    if policy == Metadata::Keep {
        return None;
    }
    let items = metadata_items(bytes)?;
    let mut out = bytes.to_vec();
    let mut changed = false;
    let mut spent = 0usize;
    let (mut blank, mut zero) = (Vec::new(), Vec::new());
    for item in items {
        let Some(payload) = bytes.get(item.start..item.end) else {
            continue;
        };
        if item.kind == ItemKind::Xmp {
            blank.push((item.start, item.end));
            continue;
        }
        spent = spent.saturating_add(payload.len());
        if spent > bytes.len() {
            zero.push((item.start, item.end));
            continue;
        }
        let replacement = exif_needs_work(payload, policy)
            .then(|| rebuilt_exif(payload, policy))
            .flatten();
        if let Some(replacement) = replacement.filter(|r| r != payload) {
            out[item.start..item.end].copy_from_slice(&replacement);
            changed = true;
        }
    }
    for (ranges, fill) in [(blank, b' '), (zero, 0)] {
        for (start, end) in merged(ranges) {
            if bytes[start..end].iter().any(|b| *b != fill) {
                out[start..end].fill(fill);
                changed = true;
            }
        }
    }
    changed.then_some(out)
}

/// The ranges sorted, with overlapping and touching ones joined.
fn merged(mut ranges: Vec<(usize, usize)>) -> Vec<(usize, usize)> {
    ranges.arrange();
    let mut out: Vec<(usize, usize)> = Vec::new();
    for (start, end) in ranges {
        match out.last_mut() {
            Some(last) if start <= last.1 => last.1 = last.1.max(end),
            _ => out.push((start, end)),
        }
    }
    out
}

/// The item payload with its TIFF block replaced and zero-padded to the old length.
fn rebuilt_exif(payload: &[u8], policy: Metadata) -> Option<Vec<u8>> {
    let tiff_at = payload.len() - exif::tiff_block(payload).len();
    if tiff_at == payload.len() {
        return Some(vec![0; payload.len()]);
    }
    let block = cleaned_exif(payload, policy).unwrap_or_else(|| exif::orientation_only(1));
    let room = payload.len() - tiff_at;
    if block.len() > room {
        return Some(vec![0; payload.len()]);
    }
    let mut out = payload[..tiff_at].to_vec();
    out.extend_from_slice(&block);
    out.resize(payload.len(), 0);
    Some(out)
}

#[derive(Clone, Copy, PartialEq)]
enum ItemKind {
    Exif,
    Xmp,
}

struct Item {
    kind: ItemKind,
    start: usize,
    end: usize,
}

struct Cursor<'a> {
    data: &'a [u8],
    at: usize,
}

impl<'a> Cursor<'a> {
    fn take(&mut self, len: usize) -> Option<&'a [u8]> {
        let out = self.data.get(self.at..self.at.checked_add(len)?)?;
        self.at += len;
        Some(out)
    }

    fn uint(&mut self, len: usize) -> Option<u64> {
        let bytes = self.take(len)?;
        Some(bytes.iter().fold(0, |acc, b| (acc << 8) | u64::from(*b)))
    }
}

/// The payload ranges of every EXIF and XMP item that sits in the file body.
fn metadata_items(bytes: &[u8]) -> Option<Vec<Item>> {
    let meta = child(bytes, b"meta")?.get(4..)?;
    let mut kinds = item_kinds(child(meta, b"iinf")?)?;
    let located = item_locations(child(meta, b"iloc")?)?;
    let mut items = Vec::new();
    for (id, start, end) in located {
        let Some(kind) = kinds.remove(&id) else {
            continue;
        };
        items.push(Item { kind, start, end });
    }
    Some(items)
}

/// The body of the first box called `name` in a run of boxes.
fn child<'a>(mut data: &'a [u8], name: &[u8; 4]) -> Option<&'a [u8]> {
    while data.len() >= HEADER {
        let size = u32::from_be_bytes(data[..4].try_into().ok()?) as usize;
        let size = if size == 0 { data.len() } else { size };
        let body = data.get(HEADER..size)?;
        if &data[4..8] == name {
            return Some(body);
        }
        data = data.get(size..)?;
    }
    None
}

/// Item ids and what they hold, for the items that can carry a location.
fn item_kinds(iinf: &[u8]) -> Option<HashMap<u32, ItemKind>> {
    let version = *iinf.first()?;
    let skip = if version == 0 { 6 } else { 8 };
    let mut rest = iinf.get(skip..)?;
    let mut kinds = HashMap::new();
    while rest.len() >= HEADER {
        let size = u32::from_be_bytes(rest[..4].try_into().ok()?) as usize;
        let body = rest.get(HEADER..size)?;
        if &rest[4..8] == b"infe"
            && let Some((id, kind)) = infe_kind(body)
        {
            kinds.entry(id).or_insert(kind);
        }
        rest = rest.get(size..)?;
    }
    Some(kinds)
}

fn infe_kind(body: &[u8]) -> Option<(u32, ItemKind)> {
    let version = *body.first()?;
    if version < 2 {
        return None;
    }
    let mut cursor = Cursor { data: body, at: 4 };
    let id = cursor.uint(if version == 2 { 2 } else { 4 })? as u32;
    cursor.take(2)?;
    let kind = cursor.take(4)?;
    if kind == b"Exif" {
        return Some((id, ItemKind::Exif));
    }
    let rest = body.get(cursor.at..)?;
    let mut strings = rest.split(|b| *b == 0).skip(1);
    let content_type = strings.next()?;
    (kind == b"mime" && content_type == b"application/rdf+xml").then_some((id, ItemKind::Xmp))
}

/// Item ids with the file range of their data, for single-extent items stored in the file body.
fn item_locations(iloc: &[u8]) -> Option<Vec<(u32, usize, usize)>> {
    let version = *iloc.first()?;
    if version > 2 {
        return None;
    }
    let mut cursor = Cursor { data: iloc, at: 4 };
    let sizes = cursor.uint(2)?;
    let (offset_size, length_size) = (
        ((sizes >> 12) & 0xF) as usize,
        ((sizes >> 8) & 0xF) as usize,
    );
    let (base_size, index_size) = (((sizes >> 4) & 0xF) as usize, (sizes & 0xF) as usize);
    let count = cursor.uint(if version < 2 { 2 } else { 4 })?;
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for _ in 0..count {
        let id = cursor.uint(if version < 2 { 2 } else { 4 })? as u32;
        let in_file = version == 0 || cursor.uint(2)? & 0xF == 0;
        cursor.take(2)?;
        let base = cursor.uint(base_size)?;
        let extents = cursor.uint(2)?;
        let index = if version >= 1 { index_size } else { 0 };
        if extents != 1 {
            cursor.take((index + offset_size + length_size).checked_mul(extents as usize)?)?;
            continue;
        }
        cursor.take(index)?;
        let (offset, length) = (cursor.uint(offset_size)?, cursor.uint(length_size)?);
        if in_file && seen.insert(id) {
            let start = usize::try_from(base.checked_add(offset)?).ok()?;
            out.push((id, start, start.checked_add(usize::try_from(length).ok()?)?));
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SOURCE: &[u8] = include_bytes!("../../../tests/fixtures/tiny_gps.heic");
    const GPS: [u8; 24] = [
        52, 0, 0, 0, 1, 0, 0, 0, 31, 0, 0, 0, 1, 0, 0, 0, 12, 0, 0, 0, 1, 0, 0, 0,
    ];

    fn has(haystack: &[u8], needle: &[u8]) -> bool {
        haystack.windows(needle.len()).any(|w| w == needle)
    }

    #[test]
    fn the_position_and_the_xmp_are_removed_and_the_length_is_kept() {
        let out = strip(SOURCE, Metadata::RemoveLocation).unwrap();
        assert_eq!(out.len(), SOURCE.len());
        assert!(!has(&out, &GPS));
        assert!(!has(&out, b"GPSLatitude"));
        assert_eq!(out[..320], SOURCE[..320], "the boxes before the data stay");
    }

    #[test]
    fn the_pixel_data_is_not_touched() {
        let out = strip(SOURCE, Metadata::RemoveAll).unwrap();
        assert_eq!(out[328..328 + 0x669], SOURCE[328..328 + 0x669]);
    }

    #[test]
    fn keeping_all_metadata_changes_nothing() {
        assert!(strip(SOURCE, Metadata::Keep).is_none());
    }

    #[test]
    fn a_file_with_nothing_to_remove_is_left_as_it_is() {
        let clean = strip(SOURCE, Metadata::RemoveLocation).unwrap();
        assert!(strip(&clean, Metadata::RemoveLocation).is_none());
    }

    #[test]
    fn a_heic_with_no_metadata_items_is_left_as_it_is() {
        let plain = include_bytes!("../../../tests/fixtures/tiny.heic");
        assert!(strip(plain, Metadata::RemoveAll).is_none());
    }

    #[test]
    fn an_avif_loses_its_position_the_same_way() {
        let avif = include_bytes!("../../../tests/fixtures/tiny_gps.avif");
        assert!(has(avif, &GPS));
        let out = strip(avif, Metadata::RemoveLocation).unwrap();
        assert_eq!(out.len(), avif.len());
        assert!(!has(&out, &GPS));
    }

    fn boxed(name: &[u8; 4], body: &[u8]) -> Vec<u8> {
        let mut out = ((body.len() + HEADER) as u32).to_be_bytes().to_vec();
        out.extend_from_slice(name);
        out.extend_from_slice(body);
        out
    }

    /// A HEIC whose one XMP item is listed in `iloc` by `entries`, each already encoded, with a tail of `tail` bytes.
    fn crafted(sizes: u16, entries: &[Vec<u8>], tail: usize) -> Vec<u8> {
        let mut infe = vec![2, 0, 0, 0, 0, 1, 0, 0];
        infe.extend_from_slice(b"mime\0application/rdf+xml\0");
        let mut iinf = vec![0, 0, 0, 0, 0, 1];
        iinf.extend(boxed(b"infe", &infe));
        let mut iloc = vec![2, 0, 0, 0];
        iloc.extend_from_slice(&sizes.to_be_bytes());
        iloc.extend_from_slice(&(entries.len() as u32).to_be_bytes());
        iloc.extend(entries.concat());
        let mut meta = vec![0, 0, 0, 0];
        meta.extend(boxed(b"iinf", &iinf));
        meta.extend(boxed(b"iloc", &iloc));
        let mut file = boxed(b"meta", &meta);
        file.extend(vec![b'x'; tail]);
        file
    }

    #[test]
    fn an_item_listed_many_times_is_blanked_once() {
        let tail = 4_000_000;
        let probe = crafted(0x4400, &[], tail);
        let at = (probe.len() - tail + 50_000 * 18) as u32;
        let entry = |at: u32, len: u32| {
            let mut e = 1u32.to_be_bytes().to_vec();
            e.extend_from_slice(&[0, 0, 0, 0, 0, 1]);
            e.extend_from_slice(&at.to_be_bytes());
            e.extend_from_slice(&len.to_be_bytes());
            e
        };
        let entries = vec![entry(at, tail as u32); 50_000];
        let file = crafted(0x4400, &entries, tail);
        let at = file.len() - tail;
        assert_eq!(metadata_items(&file).unwrap().len(), 1);
        let out = strip(&file, Metadata::RemoveLocation).unwrap();
        assert!(out[at..].iter().all(|b| *b == b' '));
    }

    #[test]
    fn every_xmp_item_is_blanked_however_many_there_are() {
        let count = 40u32;
        let mut iinf = vec![0, 0, 0, 0];
        iinf.extend_from_slice(&(count as u16).to_be_bytes());
        let mut iloc = vec![2, 0, 0, 0];
        iloc.extend_from_slice(&0x4400u16.to_be_bytes());
        iloc.extend_from_slice(&count.to_be_bytes());
        for id in 1..=count {
            let mut infe = vec![2, 0, 0, 0];
            infe.extend_from_slice(&(id as u16).to_be_bytes());
            infe.extend_from_slice(&[0, 0]);
            infe.extend_from_slice(b"mime\0application/rdf+xml\0");
            iinf.extend(boxed(b"infe", &infe));
        }
        let probe = {
            let mut meta = vec![0, 0, 0, 0];
            meta.extend(boxed(b"iinf", &iinf));
            meta.extend(boxed(b"iloc", &vec![0; 10 + 18 * count as usize]));
            boxed(b"meta", &meta).len() as u32
        };
        for id in 1..=count {
            iloc.extend_from_slice(&id.to_be_bytes());
            iloc.extend_from_slice(&[0, 0, 0, 0, 0, 1]);
            iloc.extend_from_slice(&(probe + (id - 1) * 8).to_be_bytes());
            iloc.extend_from_slice(&8u32.to_be_bytes());
        }
        let mut meta = vec![0, 0, 0, 0];
        meta.extend(boxed(b"iinf", &iinf));
        meta.extend(boxed(b"iloc", &iloc));
        let mut file = boxed(b"meta", &meta);
        assert_eq!(file.len() as u32, probe);
        file.extend(b"MARKER!!".repeat(count as usize));
        let out = strip(&file, Metadata::RemoveLocation).unwrap();
        assert!(!has(&out, b"MARKER"));
    }

    #[test]
    fn extents_that_take_no_bytes_do_not_cost_a_loop_each() {
        let entry = {
            let mut e = 1u32.to_be_bytes().to_vec();
            e.extend_from_slice(&[0, 0, 0, 0, 0xFF, 0xFF]);
            e
        };
        let file = crafted(0x0000, &vec![entry; 100_000], 16);
        let started = std::time::Instant::now();
        assert!(strip(&file, Metadata::RemoveLocation).is_none());
        assert!(started.elapsed() < std::time::Duration::from_secs(2));
    }

    #[test]
    fn a_truncated_file_does_not_panic() {
        for len in (0..SOURCE.len()).step_by(7) {
            let _ = strip(&SOURCE[..len], Metadata::RemoveAll);
        }
    }
}
