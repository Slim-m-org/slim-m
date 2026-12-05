// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The judgements behind each alert, as plain functions of what was observed so each can be
//! tested without a clock, a disk or a network.

use std::time::Duration;

use crate::store::SweepStatus;

/// How long LiveKit must stay unreachable before admins hear about it.
pub const LIVEKIT_GRACE_MS: i64 = 2 * 60 * 1000;

/// Consecutive sends the push relay never answered before it counts as failing.
pub const RELAY_FAILURE_LIMIT: u32 = 3;

/// A recorded sweep that has missed this many ticks in a row is failing.
pub const SWEEP_MISSED_TICKS: u32 = 3;

/// Remembers since when LiveKit has been unreachable.
#[derive(Debug, Default)]
pub struct LivekitWatch {
    unreachable_since_ms: Option<i64>,
}

impl LivekitWatch {
    /// `reachable` is `None` when no SFU is configured. Returns the problem once the outage has
    /// outlasted [`LIVEKIT_GRACE_MS`].
    pub fn observe(&mut self, now_ms: i64, reachable: Option<bool>) -> Option<String> {
        if reachable != Some(false) {
            self.unreachable_since_ms = None;
            return None;
        }
        let since = *self.unreachable_since_ms.get_or_insert(now_ms);
        (now_ms - since >= LIVEKIT_GRACE_MS)
            .then(|| "The voice server (LiveKit) has not answered for over 2 minutes.".to_owned())
    }
}

/// Free bytes on the filesystem holding `path`, or `None` when it cannot be read.
pub fn free_bytes(path: &std::path::Path) -> Option<u64> {
    crate::capacity::host::disk_bytes(path).map(|(free, _)| free)
}

/// The problem when `free` is under the threshold. A threshold of 0 turns the check off.
pub fn disk_problem(free: u64, min_free_mb: u64) -> Option<String> {
    let min_free = min_free_mb.saturating_mul(1024 * 1024);
    (min_free > 0 && free < min_free).then(|| {
        format!(
            "Only {} MB are free on the data disk; the alert threshold is {min_free_mb} MB.",
            free / (1024 * 1024)
        )
    })
}

/// Names the recorded sweeps that have missed [`SWEEP_MISSED_TICKS`] ticks.
///
/// A sweep records a run only when it succeeds, so missed ticks are failed passes. `uptime`
/// keeps a server that was just started from blaming a sweep that never recorded a run and has
/// not had its turns yet; a recorded run that is too old counts whatever the uptime.
pub fn failing_sweeps(
    schedule: &[(&str, Duration)],
    recorded: &[SweepStatus],
    now_ms: i64,
    uptime: Duration,
) -> Vec<String> {
    schedule
        .iter()
        .filter_map(|(name, interval)| {
            let allowance = *interval * SWEEP_MISSED_TICKS;
            let last = recorded
                .iter()
                .find(|sweep| sweep.name == *name)
                .map(|sweep| sweep.last_run_at);
            if last.is_none() && uptime < allowance {
                return None;
            }
            let overdue = last.is_none_or(|at| now_ms - at > allowance.as_millis() as i64);
            overdue.then(|| (*name).to_owned())
        })
        .collect()
}

/// How many picture files an alert names before it only counts the rest.
const NAMED_PICTURES: usize = 5;

/// `bytes` as an operator reads a size at a glance.
pub fn size_label(bytes: u64) -> String {
    const KB: f64 = 1024.0;
    let value = bytes as f64;
    match bytes {
        0..1024 => format!("{bytes} bytes"),
        1024..1_048_576 => format!("{:.1} KB", value / KB),
        1_048_576..1_073_741_824 => format!("{:.1} MB", value / (KB * KB)),
        _ => format!("{:.1} GB", value / (KB * KB * KB)),
    }
}

/// The problem while blob sealing waits for room on the backup disk.
pub fn sealing_paused_problem(free: u64, needed: u64) -> String {
    format!(
        "Encryption at rest is paused, so {} of stored media stays unencrypted on the data disk: \
         the backup disk has {} free and needs room for a sealed copy beside the plain one it \
         keeps. Free space on the backup disk, or let the nightly backup prune its mirror \
         (SLIMM_BACKUP_PRUNE_MIRROR=1).",
        size_label(needed),
        size_label(free)
    )
}

/// The problem while profile pictures cannot be proven whole, so the backup cannot check them.
pub fn unproven_pictures_problem(files: &[String]) -> Option<String> {
    if files.is_empty() {
        return None;
    }
    let mut named = files
        .iter()
        .take(NAMED_PICTURES)
        .map(String::as_str)
        .collect::<Vec<_>>()
        .join(", ");
    if files.len() > NAMED_PICTURES {
        named = format!("{named} and {} more", files.len() - NAMED_PICTURES);
    }
    Some(format!(
        "These profile pictures do not open with the data key, or differ from what the server \
         recorded, so the backup cannot check them and keeps its last good copy: {named}. Ask \
         their owners to upload them again."
    ))
}

/// The problem when the push relay has refused to answer [`RELAY_FAILURE_LIMIT`] sends in a row.
pub fn relay_problem(consecutive_failures: u32) -> Option<String> {
    (consecutive_failures >= RELAY_FAILURE_LIMIT).then(|| {
        format!("The push relay has not answered the last {consecutive_failures} notifications.")
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: Duration = Duration::from_secs(3600);

    fn ran(name: &str, at: i64) -> SweepStatus {
        SweepStatus {
            name: name.to_owned(),
            last_run_at: at,
            last_reclaimed: 0,
        }
    }

    #[test]
    fn livekit_is_quiet_until_two_minutes_of_silence() {
        let mut watch = LivekitWatch::default();
        assert_eq!(watch.observe(0, Some(false)), None);
        assert_eq!(watch.observe(LIVEKIT_GRACE_MS - 1, Some(false)), None);
        assert!(watch.observe(LIVEKIT_GRACE_MS, Some(false)).is_some());
    }

    #[test]
    fn a_livekit_answer_restarts_the_clock() {
        let mut watch = LivekitWatch::default();
        watch.observe(0, Some(false));
        assert_eq!(watch.observe(60_000, Some(true)), None);
        assert_eq!(watch.observe(LIVEKIT_GRACE_MS, Some(false)), None);
    }

    #[test]
    fn no_sfu_is_never_an_outage() {
        let mut watch = LivekitWatch::default();
        assert_eq!(watch.observe(0, None), None);
        assert_eq!(watch.observe(i64::MAX / 2, None), None);
    }

    #[test]
    fn disk_alert_fires_below_the_threshold_only() {
        assert!(disk_problem(10 * 1024 * 1024, 100).is_some());
        assert_eq!(disk_problem(100 * 1024 * 1024, 100), None);
    }

    #[test]
    fn a_zero_threshold_turns_the_disk_alert_off() {
        assert_eq!(disk_problem(0, 0), None);
    }

    #[test]
    fn the_data_directory_reports_some_free_space() {
        assert!(free_bytes(&std::env::temp_dir()).is_some());
    }

    #[test]
    fn a_sweep_is_failing_after_three_missed_ticks() {
        let schedule = [("token", 6 * HOUR)];
        let now = 100 * 3_600_000;
        let stale = [ran("token", now - 19 * 3_600_000)];
        assert_eq!(failing_sweeps(&schedule, &stale, now, 30 * HOUR), ["token"]);
        let fresh = [ran("token", now - 17 * 3_600_000)];
        assert!(failing_sweeps(&schedule, &fresh, now, 30 * HOUR).is_empty());
    }

    #[test]
    fn a_stale_recorded_run_is_failing_even_in_a_young_process() {
        let schedule = [("token", 6 * HOUR)];
        let now = 100 * 3_600_000;
        let stale = [ran("token", now - 19 * 3_600_000)];
        assert_eq!(failing_sweeps(&schedule, &stale, now, HOUR), ["token"]);
    }

    #[test]
    fn a_young_process_does_not_blame_a_sweep() {
        let schedule = [("token", 6 * HOUR)];
        assert!(failing_sweeps(&schedule, &[], 0, HOUR).is_empty());
    }

    #[test]
    fn a_sweep_that_never_recorded_is_failing_once_it_has_had_its_turns() {
        let schedule = [("attachments", HOUR)];
        assert_eq!(failing_sweeps(&schedule, &[], 0, 4 * HOUR), ["attachments"]);
    }

    #[test]
    fn sizes_read_at_a_glance() {
        assert_eq!(size_label(500), "500 bytes");
        assert_eq!(size_label(1536), "1.5 KB");
        assert_eq!(size_label(3 * 1024 * 1024), "3.0 MB");
        assert_eq!(size_label(5 * 1024 * 1024 * 1024), "5.0 GB");
    }

    #[test]
    fn a_long_list_of_pictures_names_five_and_counts_the_rest() {
        assert_eq!(unproven_pictures_problem(&[]), None);
        let files: Vec<String> = (0..7).map(|i| format!("p{i}.sealed")).collect();
        let problem = unproven_pictures_problem(&files).unwrap();
        assert!(problem.contains("p4.sealed and 2 more"), "{problem}");
        assert!(!problem.contains("p5.sealed"), "{problem}");
    }

    #[test]
    fn the_relay_needs_three_misses_in_a_row() {
        assert_eq!(relay_problem(2), None);
        assert!(relay_problem(3).is_some());
    }
}
