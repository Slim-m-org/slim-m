// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Sound files made of numbers, for tests that upload one.

/// A PCM wav of `data_len` bytes at 8000 Hz mono 16-bit, so 16000 bytes is one second.
pub fn wav(data_len: usize) -> Vec<u8> {
    let mut out = b"RIFF".to_vec();
    out.extend_from_slice(&((36 + data_len) as u32).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&[1, 0, 1, 0]);
    out.extend_from_slice(&8000u32.to_le_bytes());
    out.extend_from_slice(&16_000u32.to_le_bytes());
    out.extend_from_slice(&[2, 0, 16, 0]);
    out.extend_from_slice(b"data");
    out.extend_from_slice(&(data_len as u32).to_le_bytes());
    out.extend(std::iter::repeat_n(7u8, data_len));
    out
}
