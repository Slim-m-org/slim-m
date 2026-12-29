// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a member chose about how others see them: the ring on their profile
//! card and what their call tile stands on. See decision 0074.

use sqlx::Sqlite;
use sqlx::query_builder::Separated;

/// What a call tile stands on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum CallTile {
    /// The banner picture, else the soft wash of the profile colour.
    #[default]
    Banner,
    /// One full colour.
    Color,
    /// The theme's own surface.
    Plain,
}

impl CallTile {
    /// The word the column and the API both use.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Banner => "banner",
            Self::Color => "color",
            Self::Plain => "plain",
        }
    }

    pub fn parse(word: &str) -> Option<Self> {
        [Self::Banner, Self::Color, Self::Plain]
            .into_iter()
            .find(|tile| tile.as_str() == word)
    }
}

/// As stored, `None` is "never chose"; as an update, `None` leaves the column as it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ProfileLook {
    pub ring: Option<bool>,
    pub call_tile: Option<CallTile>,
    /// The colour of a [`CallTile::Color`] tile as 0xRRGGBB, `None` for the profile colour.
    pub call_tile_rgb: Option<i64>,
}

impl ProfileLook {
    pub(super) fn from_columns(ring: Option<i64>, tile: Option<&str>, rgb: Option<i64>) -> Self {
        Self {
            ring: ring.map(|on| on != 0),
            call_tile: tile.and_then(CallTile::parse),
            call_tile_rgb: rgb,
        }
    }

    /// Adds a `SET` for each choice made; whether there was any.
    pub(super) fn push_sets(self, sets: &mut Separated<'_, Sqlite, &'static str>) -> bool {
        if let Some(ring) = self.ring {
            sets.push("profile_ring = ").push_bind_unseparated(ring);
        }
        if let Some(tile) = self.call_tile {
            sets.push("call_tile = ")
                .push_bind_unseparated(tile.as_str());
        }
        if let Some(rgb) = self.call_tile_rgb {
            sets.push("call_tile_rgb = ").push_bind_unseparated(rgb);
        }
        self != Self::default()
    }
}
