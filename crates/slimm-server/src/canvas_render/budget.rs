// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What one render may spend, and the stop signal a render polls, so no board can hold a render slot or a gigabyte.

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

/// The most bytes of SVG one render writes, which also bounds what the rasteriser parses.
pub const MAX_SVG_BYTES: usize = 8 * 1024 * 1024;
/// The most text lines one render writes, across every object.
pub const MAX_TEXT_LINES: usize = 6_000;
/// The most characters of text one render lays out, across every object.
pub const MAX_TEXT_CHARS: usize = 120_000;
/// The most stroke points one render writes, across every object.
pub const MAX_POINTS: usize = 300_000;

/// The most weighted pixels one render may paint or decode, across every object; the weights make a pixel of ink or picture cost what it takes to draw, and the rasteriser also stops between objects.
///
/// One picture over the largest output is 64 million, so this fits that and the decode of a 4K original.
pub const MAX_PIXELS: u64 = 73_000_000;

/// Stops a render when its deadline passes or its request gives up.
#[derive(Debug)]
pub struct Cancel {
    stopped: AtomicBool,
    deadline: Instant,
}

/// A render that was told to stop.
#[derive(Debug, PartialEq, Eq)]
pub struct Cancelled;

impl Cancel {
    pub fn new(deadline: Instant) -> Self {
        Self {
            stopped: AtomicBool::new(false),
            deadline,
        }
    }

    pub fn stop(&self) {
        self.stopped.store(true, Ordering::Relaxed);
    }

    pub fn check(&self) -> Result<(), Cancelled> {
        if self.stopped.load(Ordering::Relaxed) || Instant::now() >= self.deadline {
            Err(Cancelled)
        } else {
            Ok(())
        }
    }
}

/// What is left to spend, and whether anything was left out for want of it.
#[derive(Debug)]
pub struct Work {
    pub lines: usize,
    pub chars: usize,
    pub points: usize,
    pub pixels: u64,
    pub truncated: bool,
}

impl Default for Work {
    fn default() -> Self {
        Self {
            lines: MAX_TEXT_LINES,
            chars: MAX_TEXT_CHARS,
            points: MAX_POINTS,
            pixels: MAX_PIXELS,
            truncated: false,
        }
    }
}

impl Work {
    /// Takes `n` characters of text, or marks the render cut and refuses.
    pub fn take_chars(&mut self, n: usize) -> bool {
        self.take(n, |w| &mut w.chars)
    }

    pub fn take_lines(&mut self, n: usize) -> bool {
        self.take(n, |w| &mut w.lines)
    }

    pub fn take_points(&mut self, n: usize) -> bool {
        self.take(n, |w| &mut w.points)
    }

    /// Takes `n` painted or decoded pixels, or marks the render cut and refuses.
    pub fn take_pixels(&mut self, n: u64) -> bool {
        if self.pixels < n {
            self.truncated = true;
            return false;
        }
        self.pixels -= n;
        true
    }

    fn take(&mut self, n: usize, pool: fn(&mut Self) -> &mut usize) -> bool {
        let left = pool(self);
        if *left < n {
            self.truncated = true;
            return false;
        }
        *left -= n;
        true
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;

    #[test]
    fn a_spent_pool_refuses_and_marks_the_render_cut() {
        let mut work = Work::default();
        assert!(work.take_lines(MAX_TEXT_LINES));
        assert!(!work.truncated);
        assert!(!work.take_lines(1));
        assert!(work.truncated);
    }

    #[test]
    fn a_stop_or_a_passed_deadline_cancels() {
        let live = Cancel::new(Instant::now() + Duration::from_secs(60));
        assert_eq!(live.check(), Ok(()));
        live.stop();
        assert_eq!(live.check(), Err(Cancelled));
        assert_eq!(Cancel::new(Instant::now()).check(), Err(Cancelled));
    }
}
