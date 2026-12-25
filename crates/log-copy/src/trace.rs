// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a start and a commit wait for, on standard error, while `SLIMM_LOG_COPY_TRACE` is set.

use std::sync::OnceLock;
use std::time::Instant;

use crate::wire;

fn is_on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| std::env::var_os("SLIMM_LOG_COPY_TRACE").is_some())
}

pub fn now(what: &str) {
    if is_on() {
        eprintln!("trace {} {what}", wire::now());
    }
}

pub fn took(began: Instant, what: impl FnOnce() -> String) {
    if is_on() {
        eprintln!("trace {} {:?} {}", wire::now(), began.elapsed(), what());
    }
}
