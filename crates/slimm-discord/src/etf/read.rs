// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! From a term that a stranger sent to a JSON value, refusing whatever Discord refuses.

use serde_json::{Map, Number, Value};

use super::tag;

/// Far deeper than any frame of a bot, and far from what the stack holds.
const DEEPEST: usize = 32;

/// The value of a term, or `None` for one that Discord does not take either.
///
/// `most` bounds what comes out as JSON would write it, since a few bytes of a term may stand
/// for many more: without it a list of small numbers grows sixteenfold in memory.
pub fn to_json(term: &[u8], most: usize) -> Option<Value> {
    let (version, rest) = term.split_first()?;
    let mut reader = Reader { rest, room: most };
    // What is left over behind the term is ignored, as on Discord.
    (*version == tag::VERSION).then(|| reader.value(DEEPEST))?
}

struct Reader<'a> {
    rest: &'a [u8],
    /// The bytes of JSON that may still come out.
    room: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, count: usize) -> Option<&'a [u8]> {
        let (taken, rest) = self.rest.split_at_checked(count)?;
        self.rest = rest;
        Some(taken)
    }

    fn array<const N: usize>(&mut self) -> Option<[u8; N]> {
        self.take(N)?.try_into().ok()
    }

    fn byte(&mut self) -> Option<u8> {
        self.array().map(|[byte]| byte)
    }

    fn short(&mut self) -> Option<usize> {
        self.array().map(|size| u16::from_be_bytes(size).into())
    }

    fn long(&mut self) -> Option<usize> {
        usize::try_from(u32::from_be_bytes(self.array()?)).ok()
    }

    fn spend(&mut self, bytes: usize) -> Option<()> {
        self.room = self.room.checked_sub(bytes)?;
        Some(())
    }

    fn value(&mut self, deeper: usize) -> Option<Value> {
        // The comma or bracket beside it, and at least one sign of its own.
        self.spend(2)?;
        match self.byte()? {
            tag::SMALL_INTEGER => self.byte().map(Value::from),
            tag::INTEGER => self.array().map(i32::from_be_bytes).map(Value::from),
            tag::SMALL_BIG => self.big().map(Value::Number),
            tag::NEW_FLOAT => {
                let float = f64::from_be_bytes(self.array()?);
                Number::from_f64(float).map(Value::Number)
            }
            tag::ATOM | tag::ATOM_UTF8 => self.short().and_then(|size| self.atom(size)),
            tag::SMALL_ATOM | tag::SMALL_ATOM_UTF8 => {
                self.byte().and_then(|size| self.atom(size.into()))
            }
            tag::BINARY => self.text().map(Value::String),
            tag::NIL => Some(Value::Array(Vec::new())),
            // How Erlang packs a list of numbers that all fit into a byte.
            tag::STRING => {
                let size = self.short()?;
                self.spend(size.checked_mul(2)?)?;
                let numbers = self.take(size)?.iter().copied();
                Some(Value::Array(numbers.map(Value::from).collect()))
            }
            tag::LIST => self.list(deeper.checked_sub(1)?),
            tag::MAP => self.map(deeper.checked_sub(1)?),
            _ => None,
        }
    }

    /// Only the three that mean something here, so that no name of a stranger is ever kept.
    fn atom(&mut self, size: usize) -> Option<Value> {
        match self.take(size)? {
            b"nil" => Some(Value::Null),
            b"true" => Some(Value::Bool(true)),
            b"false" => Some(Value::Bool(false)),
            _ => None,
        }
    }

    fn text(&mut self) -> Option<String> {
        let size = self.long()?;
        self.spend(size)?;
        let text = std::str::from_utf8(self.take(size)?).ok()?;
        Some(text.to_owned())
    }

    fn big(&mut self) -> Option<Number> {
        let size = usize::from(self.byte()?);
        let is_negative = match self.byte()? {
            0 => false,
            1 => true,
            _ => return None,
        };
        let mut bytes = [0; 8];
        bytes.get_mut(..size)?.copy_from_slice(self.take(size)?);
        self.spend(size * 2)?;
        let number = u64::from_le_bytes(bytes);
        match is_negative {
            true => 0_i64.checked_sub_unsigned(number).map(Number::from),
            false => Some(number.into()),
        }
    }

    /// Grows by what is really there: the count alone may promise four thousand million.
    fn list(&mut self, deeper: usize) -> Option<Value> {
        let mut list = Vec::new();
        for _ in 0..self.long()? {
            list.push(self.value(deeper)?);
        }
        (self.byte()? == tag::NIL).then_some(Value::Array(list))
    }

    fn map(&mut self, deeper: usize) -> Option<Value> {
        let mut map = Map::new();
        for _ in 0..self.long()? {
            // Discord closes on a key that is an atom.
            if self.byte()? != tag::BINARY {
                return None;
            }
            self.spend(3)?;
            let key = self.text()?;
            map.insert(key, self.value(deeper)?);
        }
        Some(Value::Object(map))
    }
}
