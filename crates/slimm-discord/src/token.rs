// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's secret in the shape of a Discord token: the bot's number in base64, six
//! characters and 38 more. Libraries and bots read the number and check the lengths.

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD_NO_PAD;

use crate::ids::Snowflake;

const MIDDLE: usize = 6;
/// 32 bytes in base64, without the filler that brings the last part to Discord's length.
const SECRET: usize = 43;
const FILLER: char = '0';

/// `None` for a secret of another length than this server makes.
pub fn wrap(bot: Snowflake, secret: &str) -> Option<String> {
    if secret.len() != SECRET || !secret.bytes().all(is_word) {
        return None;
    }
    let (middle, rest) = secret.split_at(MIDDLE);
    let number = STANDARD_NO_PAD.encode(bot.to_string());
    Some(format!("{number}.{middle}.{rest}{FILLER}"))
}

/// Whose token it says it is, and the secret that has to prove it.
pub fn unwrap(token: &str) -> Option<(Snowflake, String)> {
    let mut parts = token.split('.');
    let (number, middle, rest) = (parts.next()?, parts.next()?, parts.next()?);
    let rest = rest.strip_suffix(FILLER)?;
    let fits = middle.len() == MIDDLE && middle.len() + rest.len() == SECRET;
    if !fits || parts.next().is_some() || !middle.bytes().chain(rest.bytes()).all(is_word) {
        return None;
    }
    let number = STANDARD_NO_PAD.decode(number).ok()?;
    let number = Snowflake::parse(std::str::from_utf8(&number).ok()?)?;
    Some((number, format!("{middle}{rest}")))
}

fn is_word(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_')
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAID: &str = "aB3-_xyzaB3-_xyzaB3-_xyzaB3-_xyzaB3-_xyz012";

    #[test]
    fn a_secret_comes_back_out_of_its_wrapping() {
        let bot = Snowflake(1_585_117_054_505_170_586);
        let token = wrap(bot, SAID).unwrap();
        let lengths: Vec<_> = token.split('.').map(str::len).collect();
        assert_eq!(lengths, [26, 6, 38]);
        assert_eq!(unwrap(&token), Some((bot, SAID.to_owned())));
    }

    #[test]
    fn anything_else_is_no_token() {
        let token = wrap(Snowflake(42), SAID).unwrap();
        for wrong in [
            String::new(),
            format!("slimbot_{SAID}"),
            format!("{token}.more"),
            token[..token.len() - 1].to_owned(),
            token.replacen('.', ".x", 1),
            token.replacen("NDI", "!!!", 1),
            token.replacen("NDI", "YWI", 1),
            token.replace('-', "\u{e9}"),
        ] {
            assert_eq!(unwrap(&wrong), None, "{wrong}");
        }
        assert_eq!(wrap(Snowflake(42), "short"), None);
    }
}
