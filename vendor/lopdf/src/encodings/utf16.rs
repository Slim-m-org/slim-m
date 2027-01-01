//! Big-endian UTF-16 as the Encoding Standard decodes it, without `encoding_rs`: that crate picks
//! its decoder at run time, which links the tables of every Chinese, Japanese and Korean encoding.

/// `bytes` as text. A byte order mark at the start wins over big-endian and is left out, and what
/// is not UTF-16 becomes U+FFFD.
pub fn decode_be(bytes: &[u8]) -> String {
    match bytes {
        [0xef, 0xbb, 0xbf, rest @ ..] => String::from_utf8_lossy(rest).into_owned(),
        [0xff, 0xfe, rest @ ..] => decode(rest, u16::from_le_bytes),
        [0xfe, 0xff, rest @ ..] => decode(rest, u16::from_be_bytes),
        _ => decode(bytes, u16::from_be_bytes),
    }
}

fn decode(bytes: &[u8], unit: fn([u8; 2]) -> u16) -> String {
    let (pairs, odd) = bytes.as_chunks::<2>();
    let units = pairs.iter().map(|pair| unit(*pair));
    let mut text: String = char::decode_utf16(units)
        .map(|c| c.unwrap_or(char::REPLACEMENT_CHARACTER))
        .collect();
    let ends_in_half = pairs.last().is_some_and(|pair| (0xd800..0xdc00).contains(&unit(*pair)));
    if !odd.is_empty() && !ends_in_half {
        text.push(char::REPLACEMENT_CHARACTER);
    }
    text
}
