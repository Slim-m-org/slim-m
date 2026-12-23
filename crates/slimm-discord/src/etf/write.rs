// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! From JSON text to a term, in one pass and with no value in between.

use std::fmt;

use serde::de::{DeserializeSeed, Error, MapAccess, SeqAccess, Visitor};
use serde::{Deserializer, de};

use super::tag;

/// Below this a number is no id that Discord ever gave, and erlpack would hand it to a bot as a
/// number where an id is text.
const LEAST_ID: u64 = 1 << 32;

/// The term that says what `json` says.
pub fn from_json(json: &str) -> Result<Vec<u8>, serde_json::Error> {
    let mut out = Vec::with_capacity(json.len() + 16);
    out.push(tag::VERSION);
    let mut from = serde_json::Deserializer::from_str(json);
    let writer = Writer {
        out: &mut out,
        text: Text::Plain,
        is_frame: true,
    };
    writer.deserialize(&mut from)?;
    from.end()?;
    Ok(out)
}

/// What a text means, which only the key above it tells.
#[derive(Clone, Copy, PartialEq)]
enum Text {
    Plain,
    /// The id of something, which goes out as a number.
    Id,
    /// One of a few fixed words, which Discord sends as an atom.
    Word,
}

impl Text {
    fn under(key: &str, is_frame: bool) -> Self {
        match key {
            "t" if is_frame => Self::Word,
            "session_type" => Self::Word,
            // Whatever the bot chose for itself comes back as it was.
            "custom_id" => Self::Plain,
            "id" | "ids" | "roles" | "mention_roles" | "applied_tags" | "not_found" => Self::Id,
            _ if key.ends_with("_id") || key.ends_with("_ids") => Self::Id,
            _ => Self::Plain,
        }
    }
}

struct Writer<'a> {
    out: &'a mut Vec<u8>,
    text: Text,
    /// Whether this is the outermost map, whose `t` names an event.
    is_frame: bool,
}

impl Writer<'_> {
    fn sized<E: de::Error>(&mut self, tag: u8, size: usize) -> Result<(), E> {
        let size = u32::try_from(size).map_err(|_| E::custom("too long for a term"))?;
        self.out.push(tag);
        self.out.extend(size.to_be_bytes());
        Ok(())
    }

    /// Puts the count of a list or map where [`Self::sized`] left room for it.
    fn count<E: de::Error>(&mut self, at: usize, count: usize) -> Result<(), E> {
        let count = u32::try_from(count).map_err(|_| E::custom("too long for a term"))?;
        self.out[at + 1..at + 5].copy_from_slice(&count.to_be_bytes());
        Ok(())
    }

    fn binary<E: de::Error>(&mut self, text: &str) -> Result<(), E> {
        self.sized(tag::BINARY, text.len())?;
        self.out.extend(text.as_bytes());
        Ok(())
    }

    /// In the old form with two bytes of length: erlpack cannot read the newer ones.
    fn atom(&mut self, name: &str) {
        self.out.push(tag::ATOM);
        self.out.extend((name.len() as u16).to_be_bytes());
        self.out.extend(name.as_bytes());
    }

    /// The names of fields are atoms. A map may also have ids or the names of languages as keys,
    /// and those stay text: a reader in Erlang keeps every atom it ever saw.
    fn key<E: de::Error>(&mut self, key: &str) -> Result<(), E> {
        match is_name(key) {
            true => {
                self.atom(key);
                Ok(())
            }
            false => self.binary(key),
        }
    }

    fn big(&mut self, number: u64, is_negative: bool) {
        let bytes = number.to_le_bytes();
        let used = 8 - number.leading_zeros() as usize / 8;
        self.out
            .extend([tag::SMALL_BIG, used as u8, u8::from(is_negative)]);
        self.out.extend(&bytes[..used]);
    }
}

fn is_name(key: &str) -> bool {
    let is_plain = |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_';
    key.len() <= 64
        && key.starts_with(|first: char| first.is_ascii_lowercase())
        && key.bytes().all(is_plain)
        && !matches!(key, "nil" | "null" | "true" | "false")
}

/// The id a text spells, if it is written just as this server writes one.
fn id(text: &str) -> Option<u64> {
    let id = text.parse().ok().filter(|id| *id >= LEAST_ID)?;
    text.starts_with(|first: char| matches!(first, '1'..='9'))
        .then_some(id)
}

impl<'de> DeserializeSeed<'de> for Writer<'_> {
    type Value = ();

    fn deserialize<D: Deserializer<'de>>(self, from: D) -> Result<(), D::Error> {
        from.deserialize_any(self)
    }
}

impl<'de> Visitor<'de> for Writer<'_> {
    type Value = ();

    fn expecting(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        to.write_str("JSON")
    }

    fn visit_unit<E: Error>(mut self) -> Result<(), E> {
        self.atom("nil");
        Ok(())
    }

    fn visit_bool<E: Error>(mut self, value: bool) -> Result<(), E> {
        self.atom(if value { "true" } else { "false" });
        Ok(())
    }

    fn visit_u64<E: Error>(mut self, value: u64) -> Result<(), E> {
        if let Ok(small) = u8::try_from(value) {
            self.out.extend([tag::SMALL_INTEGER, small]);
        } else if let Ok(number) = i32::try_from(value) {
            self.out.push(tag::INTEGER);
            self.out.extend(number.to_be_bytes());
        } else {
            self.big(value, false);
        }
        Ok(())
    }

    fn visit_i64<E: Error>(mut self, value: i64) -> Result<(), E> {
        if let Ok(positive) = u64::try_from(value) {
            return self.visit_u64(positive);
        }
        match i32::try_from(value) {
            Ok(number) => {
                self.out.push(tag::INTEGER);
                self.out.extend(number.to_be_bytes());
            }
            Err(_) => self.big(value.unsigned_abs(), true),
        }
        Ok(())
    }

    fn visit_f64<E: Error>(self, value: f64) -> Result<(), E> {
        self.out.push(tag::NEW_FLOAT);
        self.out.extend(value.to_be_bytes());
        Ok(())
    }

    fn visit_str<E: Error>(mut self, text: &str) -> Result<(), E> {
        match (self.text, id(text)) {
            (Text::Id, Some(id)) => self.big(id, false),
            (Text::Word, _) if text.len() <= 64 => self.atom(text),
            _ => self.binary(text)?,
        }
        Ok(())
    }

    fn visit_seq<A: SeqAccess<'de>>(mut self, mut list: A) -> Result<(), A::Error> {
        let at = self.out.len();
        self.sized(tag::LIST, 0)?;
        let mut count = 0;
        while list
            .next_element_seed(Writer {
                out: &mut *self.out,
                text: self.text,
                is_frame: false,
            })?
            .is_some()
        {
            count += 1;
        }
        if count == 0 {
            self.out.truncate(at);
        } else {
            self.count(at, count)?;
        }
        self.out.push(tag::NIL);
        Ok(())
    }

    fn visit_map<A: MapAccess<'de>>(mut self, mut map: A) -> Result<(), A::Error> {
        let at = self.out.len();
        self.sized(tag::MAP, 0)?;
        let mut count = 0;
        while let Some(key) = map.next_key::<std::borrow::Cow<'de, str>>()? {
            self.key(&key)?;
            map.next_value_seed(Writer {
                out: &mut *self.out,
                text: Text::under(&key, self.is_frame),
                is_frame: false,
            })?;
            count += 1;
        }
        self.count(at, count)
    }
}
