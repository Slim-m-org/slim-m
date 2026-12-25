// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a process ends when its run may not go on.

use std::{fmt, io};

/// The exit status when this process must not write another byte.
pub const ENDED: i32 = 70;

/// The exit status when another start is needed for the second place: it asked for every database anew, or did not
/// let this one start. Nothing is wrong with the Space, so the keeper does not count it as a crash.
pub const BEGINS_ANEW: i32 = 71;

/// The second place did not come, or needs another start.
#[derive(Debug)]
struct NoPlace(String);

impl fmt::Display for NoPlace {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        to.write_str(&self.0)
    }
}

impl std::error::Error for NoPlace {}

pub(super) fn no_place(kind: io::ErrorKind, why: String) -> io::Error {
    io::Error::new(kind, NoPlace(why))
}

/// Whether a start failed only because of the second place.
pub fn is_no_place(err: &io::Error) -> bool {
    err.get_ref()
        .and_then(|it| it.downcast_ref::<NoPlace>())
        .is_some()
}

/// After [`is_no_place`]: ends this process so that it is started again.
pub fn end_without_place(err: &io::Error) -> ! {
    end_with(BEGINS_ANEW, &err.to_string())
}

pub fn end_process(why: &str) -> ! {
    end_with(ENDED, why)
}

pub(super) fn end_with(status: i32, why: &str) -> ! {
    unsafe extern "C" {
        fn _exit(status: i32) -> !;
    }
    eprintln!("log-copy: {why}; ending the process");
    // SAFETY: always sound. `exit` would run handlers and close databases, which writes.
    unsafe { _exit(status) }
}
