// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the installed list says a module has run and stored.

use serde::Serialize;

use crate::module_runtime::{MAX_ENTRIES, MAX_TOTAL_BYTES};
use crate::store::{ModuleRunStat, StorageUsage};

#[derive(Serialize)]
pub(in crate::http) struct RunStatDto {
    command: String,
    run_count: i64,
    failure_count: i64,
    last_run_at: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_ok_at: Option<i64>,
    /// When the current run of failures began; absent while the last run succeeded.
    #[serde(skip_serializing_if = "Option::is_none")]
    failing_since: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_error_at: Option<i64>,
    last_duration_ms: i64,
    max_duration_ms: i64,
    /// Fuel the last run burned; absent when it could not be read. The limit is on the module.
    #[serde(skip_serializing_if = "Option::is_none")]
    last_fuel_used: Option<i64>,
    max_fuel_used: i64,
}

impl From<ModuleRunStat> for RunStatDto {
    fn from(s: ModuleRunStat) -> Self {
        Self {
            command: s.command,
            run_count: s.run_count,
            failure_count: s.failure_count,
            last_run_at: s.last_run_at,
            last_ok_at: s.last_ok_at,
            failing_since: s.failing_since,
            last_error: s.last_error,
            last_error_at: s.last_error_at,
            last_duration_ms: s.last_duration_ms,
            max_duration_ms: s.max_duration_ms,
            last_fuel_used: s.last_fuel_used,
            max_fuel_used: s.max_fuel_used,
        }
    }
}

#[derive(Serialize)]
pub(in crate::http) struct StorageDto {
    entries: i64,
    bytes: i64,
    max_entries: i64,
    max_bytes: i64,
    /// What the module's web app keeps for members, outside the allowance above.
    member_entries: i64,
    member_bytes: i64,
}

impl From<StorageUsage> for StorageDto {
    fn from(u: StorageUsage) -> Self {
        Self {
            entries: u.entries,
            bytes: u.bytes,
            max_entries: MAX_ENTRIES as i64,
            max_bytes: MAX_TOTAL_BYTES as i64,
            member_entries: u.member_entries,
            member_bytes: u.member_bytes,
        }
    }
}
