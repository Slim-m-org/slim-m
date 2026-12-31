// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The length of an Ogg file with one stream of Opus or Vorbis, from the time its last page ends.

use super::{le16, le32};

/// Opus counts in this rate, whatever was recorded.
const OPUS_RATE: u32 = 48_000;
/// A page in which no packet ends has no time of its own.
const NO_TIME: u64 = u64::MAX;
/// The packets before the sound, and the first of Vorbis, which plays nothing yet.
const SILENT_PACKETS: usize = 4;
const HEADER: usize = 27;

struct Page<'a> {
    time: u64,
    body: &'a [u8],
    /// How many packets end in it.
    packets: usize,
    len: usize,
}

/// `None` unless whole pages of one stream make up the file, each of them later than the one before:
/// a file that plays for longer than its pages say must not pass for a short one.
pub(super) fn length(bytes: &[u8]) -> Option<i64> {
    let (mut rest, mut ends, mut silent) = (bytes, 0, 0);
    let serial = le32(bytes, 14)?;
    let (rate, skipped) = head(page(bytes)?.body)?;
    while !rest.is_empty() {
        let page = page(rest)?;
        let is_later = match page.packets {
            _ if page.body.is_empty() => page.time == NO_TIME || page.time == ends,
            0 => page.time == NO_TIME,
            _ if page.time == 0 => ends == 0,
            _ => page.time != NO_TIME && page.time > ends,
        };
        if le32(rest, 14)? != serial || !is_later {
            return None;
        }
        if page.time != NO_TIME {
            ends = page.time;
        }
        silent += if ends == 0 { page.packets } else { 0 };
        rest = &rest[page.len..];
    }
    if silent > SILENT_PACKETS {
        return None;
    }
    let samples = ends.checked_sub(skipped).filter(|samples| *samples > 0)?;
    i64::try_from(samples.checked_mul(1000)? / u64::from(rate)).ok()
}

fn page(bytes: &[u8]) -> Option<Page<'_>> {
    let header = bytes.get(..HEADER)?;
    if !header.starts_with(b"OggS\0") {
        return None;
    }
    let begins = HEADER + usize::from(header[26]);
    let sizes = bytes.get(HEADER..begins)?;
    let len = begins + sizes.iter().map(|size| usize::from(*size)).sum::<usize>();
    Some(Page {
        time: u64::from_le_bytes(header[6..14].try_into().ok()?),
        body: bytes.get(begins..len)?,
        packets: sizes.iter().filter(|size| **size < 255).count(),
        len,
    })
}

/// How many samples a second the times of the pages count, and how many at the start are not played.
fn head(packet: &[u8]) -> Option<(u32, u64)> {
    if packet.starts_with(b"OpusHead") {
        return Some((OPUS_RATE, u64::from(le16(packet, 10)?)));
    }
    let is_vorbis = packet.starts_with(b"\x01vorbis");
    let rate = le32(packet, 12).filter(|_| is_vorbis)?;
    (8_000..=192_000).contains(&rate).then_some((rate, 0))
}

#[cfg(test)]
mod tests {
    use super::length;

    fn page(serial: u32, time: u64, body: &[u8]) -> Vec<u8> {
        let mut page = b"OggS\0\0".to_vec();
        page.extend(time.to_le_bytes());
        page.extend(serial.to_le_bytes());
        page.extend([0; 8]);
        page.push(1);
        page.push(body.len() as u8);
        page.extend(body);
        page
    }

    fn head() -> Vec<u8> {
        [
            b"OpusHead\x01\x02".as_slice(),
            &312_u16.to_le_bytes(),
            &[0; 7],
        ]
        .concat()
    }

    fn opus(ends: u64) -> Vec<u8> {
        [
            page(7, 0, &head()),
            page(7, u64::MAX, &[1; 255]),
            page(7, ends, &[2; 9]),
        ]
        .concat()
    }

    #[test]
    fn opus_and_vorbis_last_until_their_last_page_ends() {
        assert_eq!(length(&opus(48_000 * 2 + 312)), Some(2000));
        let mut head = b"\x01vorbis\0\0\0\0\x02".to_vec();
        head.extend(44_100_u32.to_le_bytes());
        let vorbis = [page(1, 0, &head), page(1, 22_050, &[0; 4])].concat();
        assert_eq!(length(&vorbis), Some(500));
    }

    #[test]
    fn a_file_that_plays_for_longer_than_its_pages_say_has_no_length() {
        let say = |times: &[u64]| {
            let sound = times.iter().map(|time| page(7, *time, &[2; 9]));
            length(&[page(7, 0, &head()), sound.collect::<Vec<_>>().concat()].concat())
        };
        assert_eq!(say(&[24_312, 48_312]), Some(1000), "the control");
        assert_eq!(say(&[48_312; 50]), None, "all at once");
        assert_eq!(say(&[48_312, 24_312]), None, "one file after another");
        assert_eq!(say(&[48_312, 0]), None);
        let mut untimed = vec![0; 50];
        untimed.push(48_312);
        assert_eq!(say(&untimed), None, "sound where the headers stand");
        assert_eq!(
            say(&[u64::MAX, 48_312]),
            None,
            "no time where a packet ends"
        );
        assert_eq!(
            length(&[opus(48_312), page(7, 48_312, b"")].concat()),
            Some(1000)
        );
    }

    #[test]
    fn what_is_no_whole_file_of_one_stream_has_no_length() {
        let whole = opus(48_312);
        assert_eq!(length(&whole[..whole.len() - 1]), None, "cut off");
        assert_eq!(
            length(&[whole.clone(), page(8, 9_600_000, &[0; 4])].concat()),
            None
        );
        assert_eq!(length(&[whole, b"more".to_vec()].concat()), None);
        assert_eq!(length(&opus(312)), None, "nothing is played");
        assert_eq!(length(&page(1, 5, b"FLAC")), None);
        assert_eq!(length(b"OggS"), None);
    }
}
