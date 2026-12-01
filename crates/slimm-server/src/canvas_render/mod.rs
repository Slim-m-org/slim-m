// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A layout picture of a canvas board for clients with no canvas of their own (decision 0147).
//!
//! The SVG is built from the stored objects with the app's colours and note sizing, not by the app's painters,
//! so it shows where things are and how they overlap, not pixel-for-pixel what the app draws.

pub mod budget;
pub mod palette;
pub mod plan;
pub mod raster;
pub mod route;
pub mod scene;
pub mod svg;
mod svg_text;
pub mod text;

/// The most objects one render draws; the topmost win when a region holds more.
pub const MAX_OBJECTS: usize = 5_000;

/// The most edge ends outside the region that are looked up to draw an edge into it.
pub const MAX_OFF_REGION_ENDS: usize = 500;

/// Bumped when drawing changes, so a cached picture of the old drawing is not served as current.
pub const RENDER_VERSION: u32 = 1;
