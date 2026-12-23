// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Erlang's External Term Format, as far as Discord's gateway speaks it.
//!
//! What goes out and what is taken was measured on Discord on 2026-12-23. [`from_json`] writes
//! the shapes seen there, and [`to_json`] takes what Discord takes of a bot and nothing else.

mod read;
#[cfg(test)]
mod tests;
mod write;

pub use read::to_json;
pub use write::from_json;

mod tag {
    pub(super) const VERSION: u8 = 131;
    pub(super) const NEW_FLOAT: u8 = 70;
    pub(super) const SMALL_INTEGER: u8 = 97;
    pub(super) const INTEGER: u8 = 98;
    pub(super) const ATOM: u8 = 100;
    pub(super) const NIL: u8 = 106;
    pub(super) const STRING: u8 = 107;
    pub(super) const LIST: u8 = 108;
    pub(super) const BINARY: u8 = 109;
    pub(super) const SMALL_BIG: u8 = 110;
    pub(super) const SMALL_ATOM: u8 = 115;
    pub(super) const MAP: u8 = 116;
    pub(super) const ATOM_UTF8: u8 = 118;
    pub(super) const SMALL_ATOM_UTF8: u8 = 119;
}
