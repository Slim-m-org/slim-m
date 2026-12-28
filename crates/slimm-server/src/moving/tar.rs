// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reading the headers of a pack that a stranger may have made. A pack has plain files with known
//! names and nothing else, so everything a tar can say beyond that is refused, not interpreted.

use anyhow::{Context, bail, ensure};

use super::{DATABASE, FACTS, FOLDER, MEDIA, MEDIA_FOLDERS, MODULES, SUMS};
use crate::export::tar::BLOCK;

/// Where a file of the pack goes, below the folder of the move.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) enum Place {
    /// The path is put together here from checked parts.
    Keep(String),
    /// Something for whoever opens the pack by hand.
    Skip,
}

#[derive(Debug, PartialEq, Eq)]
pub(super) struct Header {
    /// Without the folder of the pack.
    pub(super) name: String,
    pub(super) size: u64,
    pub(super) place: Place,
}

/// A stored file's name, in both formats: its content's name or its owner's, and what it is.
pub(super) fn is_media_name(name: &str) -> bool {
    let plain = |byte: u8| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.');
    !name.is_empty() && name.len() <= 100 && !name.starts_with('.') && name.bytes().all(plain)
}

fn place_of(name: &str) -> Option<Place> {
    if [FACTS, SUMS, DATABASE].contains(&name) {
        return Some(Place::Keep(name.to_owned()));
    }
    if let Some(module) = name.strip_prefix(MODULES) {
        let id = module.strip_suffix(".db")?;
        return crate::module_runtime::valid_file_id(id).then(|| Place::Keep(name.to_owned()));
    }
    if let Some(file) = name.strip_prefix(MEDIA) {
        let (folder, file) = file.split_once('/')?;
        let fits = MEDIA_FOLDERS.contains(&folder) && is_media_name(file);
        return fits.then(|| Place::Keep(name.to_owned()));
    }
    // Only beside the data, where nothing of the Space is looked for.
    (!name.contains('/') && !name.is_empty()).then_some(Place::Skip)
}

/// `None` for the empty block at the end.
pub(super) fn read(block: &[u8; BLOCK]) -> anyhow::Result<Option<Header>> {
    if block.iter().all(|byte| *byte == 0) {
        return Ok(None);
    }
    ensure!(&block[257..262] == b"ustar", "this is no pack of a Space");
    let sum: u64 = block.iter().map(|byte| u64::from(*byte)).sum::<u64>()
        - block[148..156]
            .iter()
            .map(|byte| u64::from(*byte))
            .sum::<u64>()
        + 8 * u64::from(b' ');
    ensure!(octal(&block[148..156])? == sum, "the pack is damaged");
    let name = whole_name(block)?;
    ensure!(
        matches!(block[156], b'0' | 0),
        "{name:?} in the pack is no plain file"
    );
    let name = name.strip_prefix(FOLDER).unwrap_or(&name).to_owned();
    let Some(place) = place_of(&name) else {
        bail!("{name:?} does not belong into a pack");
    };
    let size = size(&block[124..136])?;
    Ok(Some(Header { name, size, place }))
}

fn whole_name(block: &[u8; BLOCK]) -> anyhow::Result<String> {
    let text = |field: &[u8]| {
        let end = field.iter().position(|byte| *byte == 0);
        let text = std::str::from_utf8(&field[..end.unwrap_or(field.len())]);
        text.map(str::to_owned)
            .context("a name in the pack is not text")
    };
    let (name, folder) = (text(&block[..100])?, text(&block[345..500])?);
    Ok(match folder.is_empty() {
        true => name,
        false => format!("{folder}/{name}"),
    })
}

fn octal(field: &[u8]) -> anyhow::Result<u64> {
    let text = std::str::from_utf8(field).context("the pack is damaged")?;
    let digits = text.trim_matches(|c| c == ' ' || c == '\0');
    u64::from_str_radix(digits, 8).context("the pack is damaged")
}

fn size(field: &[u8]) -> anyhow::Result<u64> {
    if field[0] != 0x80 {
        return octal(field);
    }
    ensure!(field[1..4] == [0; 3], "a file in the pack is too large");
    let bytes = field[4..12].try_into().context("the pack is damaged")?;
    Ok(u64::from_be_bytes(bytes))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::export::tar::header_block;

    fn named(name: &str) -> anyhow::Result<Option<Header>> {
        read(&header_block(name, 5, 0).unwrap())
    }

    #[test]
    fn what_the_writer_makes_is_read_back() {
        let sha = "a".repeat(64);
        for name in [
            "slimm-pack.json".to_owned(),
            "data/slimm.db".to_owned(),
            "data/modules/dice-roller.db".to_owned(),
            format!("data/media/attachments/{sha}.original.sealed"),
            format!("data/media/avatars/{sha}"),
        ] {
            let found = named(&format!("{FOLDER}{name}")).unwrap().unwrap();
            assert_eq!(found.place, Place::Keep(name.clone()));
            assert_eq!((found.name, found.size), (name, 5));
        }
        let big = read(&header_block("x", 9 << 30, 0).unwrap()).unwrap();
        assert_eq!(big.unwrap().size, 9 << 30);
    }

    #[test]
    fn nothing_reaches_outside() {
        for name in [
            "../slimm.db",
            "/etc/passwd",
            "data/../../x",
            "data/slimm.db-wal",
            "data/slimm.db/x",
            "data/modules/../slimm.db",
            "data/modules/a/b.db",
            "data/modules/.db",
            "data/media/attachments/../x",
            "data/media/attachments/..",
            "data/media/attachments/.hidden",
            "data/media/attachments/a/b",
            "data/media/exports/x",
            "data/key",
            "slimm-space/slimm-space/x",
        ] {
            assert!(named(name).is_err(), "{name}");
        }
        assert_eq!(named("README.txt").unwrap().unwrap().place, Place::Skip);
    }

    #[test]
    fn links_folders_and_devices_are_refused() {
        for kind in b"123456xLKg" {
            let mut block = header_block("data/slimm.db", 0, 0).unwrap();
            block[156] = *kind;
            let sum: u32 = block.iter().enumerate().fold(0, |sum, (at, byte)| {
                sum + u32::from(if (148..156).contains(&at) {
                    b' '
                } else {
                    *byte
                })
            });
            block[148..156].copy_from_slice(format!("{sum:06o}\0 ").as_bytes());
            assert!(read(&block).is_err(), "{}", char::from(*kind));
        }
    }

    #[test]
    fn a_changed_header_is_damaged() {
        let mut block = header_block("data/slimm.db", 5, 0).unwrap();
        block[124] = b'7';
        assert!(read(&block).is_err());
    }
}
