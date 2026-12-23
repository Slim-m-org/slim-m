// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Frame compression: one stream over the whole connection, as libraries ask for it.

use flate2::{Compress, Compression, FlushCompress};

use super::encoding::Written;

/// The largest block zstd allows in the window announced below.
const ZSTD_BLOCK: usize = 128 * 1024;
/// Magic number, no flags, and a window of 128 KiB.
const ZSTD_OPENING: [u8; 6] = [0x28, 0xB5, 0x2F, 0xFD, 0x00, 0x38];

pub(super) enum Packing {
    Plain,
    /// Each frame ends in a sync flush, the four bytes a library looks for.
    Zlib(Box<Compress>),
    /// Valid zstd that stores its bytes as they are: a compressor would need a C library
    /// for a saving nobody has asked for. True once the opening was sent.
    Zstd(bool),
}

pub(super) enum Packed {
    Text(String),
    Binary(Vec<u8>),
}

impl Packing {
    /// `None` for a kind this server does not know.
    pub(super) fn named(name: Option<&str>) -> Option<Self> {
        match name {
            None | Some("") => Some(Self::Plain),
            Some("zlib-stream") => Some(Self::Zlib(Box::new(Compress::new(
                Compression::fast(),
                true,
            )))),
            Some("zstd-stream") => Some(Self::Zstd(false)),
            Some(_) => None,
        }
    }

    pub(super) fn pack(&mut self, frame: Written<'_>) -> anyhow::Result<Packed> {
        match self {
            Self::Plain => Ok(match frame {
                Written::Text(text) => Packed::Text(text.to_owned()),
                Written::Term(term) => Packed::Binary(term),
            }),
            Self::Zlib(stream) => deflate(stream, frame.bytes()).map(Packed::Binary),
            Self::Zstd(opened) => {
                let frame = frame.bytes();
                let mut out = Vec::with_capacity(frame.len() + 16);
                if !std::mem::replace(opened, true) {
                    out.extend(ZSTD_OPENING);
                }
                for block in frame.chunks(ZSTD_BLOCK) {
                    // Size above a two-bit type, raw, above the bit that marks a last block.
                    let header = u32::try_from(block.len())? << 3;
                    out.extend(&header.to_le_bytes()[..3]);
                    out.extend(block);
                }
                Ok(Packed::Binary(out))
            }
        }
    }
}

fn deflate(stream: &mut Compress, mut input: &[u8]) -> anyhow::Result<Vec<u8>> {
    let mut out = Vec::with_capacity(input.len() / 2 + 64);
    loop {
        let before = stream.total_in();
        stream.compress_vec(input, &mut out, FlushCompress::Sync)?;
        input = &input[usize::try_from(stream.total_in() - before)?..];
        // Room left over means that the flush is complete.
        if input.is_empty() && out.len() < out.capacity() {
            return Ok(out);
        }
        out.reserve(input.len() / 2 + 256);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bytes(packing: &mut Packing, frame: &str) -> Vec<u8> {
        match packing.pack(Written::Text(frame)).unwrap() {
            Packed::Binary(bytes) => bytes,
            Packed::Text(_) => panic!("not compressed"),
        }
    }

    #[test]
    fn every_zlib_frame_can_be_read_as_it_arrives() {
        let mut packing = Packing::named(Some("zlib-stream")).unwrap();
        let mut reader = flate2::Decompress::new(true);
        for frame in ["{\"op\":10}".to_owned(), "ab c".repeat(50_000)] {
            let packed = bytes(&mut packing, &frame);
            assert!(packed.ends_with(&[0, 0, 0xFF, 0xFF]));
            let mut text = Vec::with_capacity(frame.len() + 1);
            let flush = flate2::FlushDecompress::Sync;
            reader.decompress_vec(&packed, &mut text, flush).unwrap();
            assert_eq!(text, frame.as_bytes());
        }
    }

    #[test]
    fn a_long_zstd_frame_is_cut_into_blocks() {
        let mut packing = Packing::named(Some("zstd-stream")).unwrap();
        let first = bytes(&mut packing, "hi");
        assert_eq!(first, [&ZSTD_OPENING[..], &[2 << 3, 0, 0], b"hi"].concat());
        let long = "x".repeat(ZSTD_BLOCK + 1);
        assert_eq!(bytes(&mut packing, &long).len(), long.len() + 6);
    }

    #[test]
    fn an_unknown_compression_is_refused() {
        assert!(Packing::named(Some("brotli")).is_none());
    }
}
