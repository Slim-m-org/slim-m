// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Writes zip files, also ones that lie about what is in them.

use std::io::{self, Write};

use flate2::write::DeflateEncoder;
use flate2::{Compression, Crc};

/// A file in a zip as it says it is, which need not be true.
#[derive(Debug, Clone, Default)]
pub struct Raw {
    pub name: String,
    pub packed: Vec<u8>,
    pub size: u64,
    pub crc: u32,
    pub method: u16,
    pub flags: u16,
}

impl Raw {
    pub fn stored(name: &str, bytes: &[u8]) -> Self {
        Self {
            packed: bytes.to_vec(),
            ..Self::sized(name, bytes)
        }
    }

    pub fn deflated(name: &str, bytes: &[u8]) -> Self {
        let mut packing = DeflateEncoder::new(Vec::new(), Compression::default());
        packing.write_all(bytes).expect("a vector takes everything");
        let packed = packing.finish().expect("a vector takes everything");
        Self {
            packed,
            method: 8,
            ..Self::sized(name, bytes)
        }
    }

    fn sized(name: &str, bytes: &[u8]) -> Self {
        let mut crc = Crc::new();
        crc.update(bytes);
        Self {
            name: name.to_owned(),
            size: bytes.len() as u64,
            crc: crc.sum(),
            ..Self::default()
        }
    }

    /// Everything both headers of a file say alike.
    fn common(&self) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(26);
        for number in [self.flags, self.method, 0, 0x21] {
            bytes.extend(number.to_le_bytes());
        }
        for number in [self.crc, self.packed.len() as u32, self.size as u32] {
            bytes.extend(number.to_le_bytes());
        }
        bytes.extend((self.name.len() as u16).to_le_bytes());
        bytes
    }
}

pub struct Writer<W> {
    into: W,
    at: u64,
    directory: Vec<u8>,
    entries: u64,
}

impl<W: Write> Writer<W> {
    pub fn new(into: W) -> Self {
        Self {
            into,
            at: 0,
            directory: Vec::new(),
            entries: 0,
        }
    }

    fn put(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.at += bytes.len() as u64;
        self.into.write_all(bytes)
    }

    pub fn add(&mut self, file: &Raw) -> io::Result<()> {
        let (at, common) = (self.at, file.common());
        self.put(
            &[
                b"PK\x03\x04\x14\0",
                &common[..],
                &[0, 0],
                file.name.as_bytes(),
            ]
            .concat(),
        )?;
        self.put(&file.packed)?;
        self.entries += 1;
        let (extra, offset) = match u32::try_from(at) {
            Ok(at) => (Vec::new(), at),
            Err(_) => ([&[1, 0, 8, 0][..], &at.to_le_bytes()].concat(), u32::MAX),
        };
        let listed = [
            b"PK\x01\x02\x14\0\x14\0",
            &common[..],
            &(extra.len() as u16).to_le_bytes(),
            &[0; 10],
            &offset.to_le_bytes(),
            file.name.as_bytes(),
            &extra,
        ];
        self.directory.extend(listed.concat());
        Ok(())
    }

    pub fn finish(mut self) -> io::Result<W> {
        let (start, size) = (self.at, self.directory.len() as u64);
        let directory = std::mem::take(&mut self.directory);
        self.put(&directory)?;
        let is_large = self.entries >= 0xffff || start >= u64::from(u32::MAX);
        if is_large {
            let end = self.at;
            let mut record = b"PK\x06\x06".to_vec();
            record.extend(44_u64.to_le_bytes());
            record.extend([45, 0, 45, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
            for number in [self.entries, self.entries, size, start] {
                record.extend(number.to_le_bytes());
            }
            record.extend(b"PK\x06\x07\0\0\0\0");
            record.extend(end.to_le_bytes());
            record.extend([1, 0, 0, 0]);
            self.put(&record)?;
        }
        let entries = self.entries.min(0xffff) as u16;
        let mut record = b"PK\x05\x06\0\0\0\0".to_vec();
        record.extend(entries.to_le_bytes());
        record.extend(entries.to_le_bytes());
        for number in [size, start] {
            record.extend(u32::try_from(number).unwrap_or(u32::MAX).to_le_bytes());
        }
        record.extend([0, 0]);
        self.put(&record)?;
        self.into.flush()?;
        Ok(self.into)
    }
}

/// Some files in one zip.
pub fn of(files: &[Raw]) -> Vec<u8> {
    let mut zip = Writer::new(Vec::new());
    for file in files {
        zip.add(file).expect("a vector takes everything");
    }
    zip.finish().expect("a vector takes everything")
}
