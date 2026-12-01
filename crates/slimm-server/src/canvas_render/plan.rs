// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What region and scale a render request asks for, checked against the limits and clamped to the board.

use super::svg::View;
use crate::store::{BOARD_MAX_X, BOARD_MAX_Y, BOARD_MIN_X, BOARD_MIN_Y, WORLD_LIMIT};

/// The widest or tallest region a request may name, in world units.
pub const MAX_REGION_SIDE: f64 = 8_192.0;
/// The most pixels one output may hold.
pub const MAX_PIXELS: u64 = 4_000_000;
pub const MIN_SCALE: f64 = 0.1;
pub const MAX_SCALE: f64 = 4.0;

/// The four corners a request named, in world units.
#[derive(Debug, Clone, Copy)]
pub struct Region {
    pub min_x: f64,
    pub min_y: f64,
    pub max_x: f64,
    pub max_y: f64,
}

/// Why a request was refused.
#[derive(Debug, PartialEq, Eq)]
pub enum Refusal {
    PartialRegion,
    NotFinite,
    Inverted,
    OutsideWorld,
    TooLarge,
    OutsideBoard,
    BadScale,
    TooManyPixels,
}

impl Refusal {
    pub fn message(&self) -> &'static str {
        match self {
            Self::PartialRegion => "a region needs min_x, min_y, max_x and max_y, or none of them",
            Self::NotFinite => "region bounds must be finite",
            Self::Inverted => "region bounds are inverted or empty",
            Self::OutsideWorld => "region is outside the world",
            Self::TooLarge => "a region is at most 8192 by 8192 world units",
            Self::OutsideBoard => "region does not overlap the board",
            Self::BadScale => "scale must be a number from 0.1 to 4",
            Self::TooManyPixels => {
                "the output is more than 4 million pixels; lower scale or ask for a smaller region"
            }
        }
    }
}

/// The region and scale to draw: the whole board when no region is named, else the region clamped to the board.
///
/// A scale left out is 1, lowered when the region would be more than [`MAX_PIXELS`] at that scale.
pub fn plan(region: [Option<f64>; 4], scale: Option<f64>) -> Result<View, Refusal> {
    let region = match region {
        [None, None, None, None] => Region {
            min_x: BOARD_MIN_X,
            min_y: BOARD_MIN_Y,
            max_x: BOARD_MAX_X,
            max_y: BOARD_MAX_Y,
        },
        [Some(min_x), Some(min_y), Some(max_x), Some(max_y)] => check(Region {
            min_x,
            min_y,
            max_x,
            max_y,
        })?,
        _ => return Err(Refusal::PartialRegion),
    };
    let clamped = Region {
        min_x: region.min_x.max(BOARD_MIN_X),
        min_y: region.min_y.max(BOARD_MIN_Y),
        max_x: region.max_x.min(BOARD_MAX_X),
        max_y: region.max_y.min(BOARD_MAX_Y),
    };
    let (w, h) = (clamped.max_x - clamped.min_x, clamped.max_y - clamped.min_y);
    if w <= 0.0 || h <= 0.0 {
        return Err(Refusal::OutsideBoard);
    }
    let scale = match scale {
        Some(scale) => explicit(scale, w, h)?,
        None => fitting(w, h),
    };
    Ok(View {
        min_x: clamped.min_x,
        min_y: clamped.min_y,
        w,
        h,
        scale,
    })
}

fn check(region: Region) -> Result<Region, Refusal> {
    let bounds = [region.min_x, region.min_y, region.max_x, region.max_y];
    if !bounds.iter().all(|v| v.is_finite()) {
        return Err(Refusal::NotFinite);
    }
    if region.min_x >= region.max_x || region.min_y >= region.max_y {
        return Err(Refusal::Inverted);
    }
    if bounds.iter().any(|v| v.abs() > WORLD_LIMIT) {
        return Err(Refusal::OutsideWorld);
    }
    if region.max_x - region.min_x > MAX_REGION_SIDE
        || region.max_y - region.min_y > MAX_REGION_SIDE
    {
        return Err(Refusal::TooLarge);
    }
    Ok(region)
}

fn pixels(w: f64, h: f64, scale: f64) -> u64 {
    let side = |len: f64| (len * scale).round().max(1.0) as u64;
    side(w) * side(h)
}

fn explicit(scale: f64, w: f64, h: f64) -> Result<f64, Refusal> {
    if !scale.is_finite() || !(MIN_SCALE..=MAX_SCALE).contains(&scale) {
        return Err(Refusal::BadScale);
    }
    if pixels(w, h, scale) > MAX_PIXELS {
        return Err(Refusal::TooManyPixels);
    }
    Ok(scale)
}

fn fitting(w: f64, h: f64) -> f64 {
    let mut scale = 1.0_f64.min((MAX_PIXELS as f64 / (w * h)).sqrt());
    // Rounding each side up can still land past the cap.
    while scale > MIN_SCALE && pixels(w, h, scale) > MAX_PIXELS {
        scale *= 0.999;
    }
    scale.max(MIN_SCALE)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NONE: [Option<f64>; 4] = [None; 4];

    fn region(a: f64, b: f64, c: f64, d: f64) -> [Option<f64>; 4] {
        [Some(a), Some(b), Some(c), Some(d)]
    }

    #[test]
    fn no_region_is_the_whole_board_at_a_scale_that_fits() {
        let view = plan(NONE, None).unwrap();
        assert_eq!((view.min_x, view.max_y()), (BOARD_MIN_X, BOARD_MAX_Y));
        let (pw, ph) = view.pixels();
        assert!(u64::from(pw) * u64::from(ph) <= MAX_PIXELS, "{pw}x{ph}");
        assert!(view.scale < 1.0);
    }

    #[test]
    fn a_small_region_defaults_to_scale_one_and_is_clamped_to_the_board() {
        let view = plan(region(-2000.0, 0.0, 100.0, 100.0), None).unwrap();
        assert_eq!((view.min_x, view.w, view.scale), (BOARD_MIN_X, 1060.0, 1.0));
    }

    #[test]
    fn every_bad_request_is_named() {
        assert_eq!(
            plan([Some(0.0), None, None, None], None),
            Err(Refusal::PartialRegion)
        );
        assert_eq!(
            plan(region(f64::NAN, 0.0, 1.0, 1.0), None),
            Err(Refusal::NotFinite)
        );
        assert_eq!(
            plan(region(5.0, 0.0, 1.0, 1.0), None),
            Err(Refusal::Inverted)
        );
        assert_eq!(
            plan(region(0.0, 0.0, 9e6, 1.0), None),
            Err(Refusal::OutsideWorld)
        );
        assert_eq!(
            plan(region(0.0, 0.0, 9000.0, 10.0), None),
            Err(Refusal::TooLarge)
        );
        assert_eq!(
            plan(region(5000.0, 0.0, 5100.0, 10.0), None),
            Err(Refusal::OutsideBoard)
        );
        assert_eq!(plan(NONE, Some(0.05)), Err(Refusal::BadScale));
        assert_eq!(plan(NONE, Some(f64::NAN)), Err(Refusal::BadScale));
        assert_eq!(plan(NONE, Some(1.0)), Err(Refusal::TooManyPixels));
    }
}
