// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server that falls asleep ends by itself, and `tokio::spawn` or `blocking::detached` tells it
//! nothing: a task started that way is cut without a word. Work that loses something then goes through `sleep::work::spawn`,
//! a repeated look takes a `sleep::work::pass`, and what may be cut is listed here with why.

use std::collections::BTreeMap;
use std::path::Path;

use crate::support::{code_only, rust_files_under};

const WITH_A_CALL: &str = "a call keeps the server awake";
const WITH_A_CONNECTION: &str = "works for an open connection, which keeps the server awake";
const TAKES_A_PASS: &str = "takes a pass for every look";
const LOSES_NOTHING: &str = "what it shows or caches is made again";

const MAY_BE_CUT: [(&str, usize, &str); 58] = [
    ("admin_alerts/monitor.rs", 1, TAKES_A_PASS),
    ("blob_seal_sweep.rs", 1, TAKES_A_PASS),
    ("blob_sealing.rs", 1, TAKES_A_PASS),
    ("call_audio/link.rs", 1, WITH_A_CALL),
    ("call_audio/marks.rs", 1, WITH_A_CALL),
    ("call_audio/runtime.rs", 3, WITH_A_CALL),
    ("call_audio/spoken_marks.rs", 1, WITH_A_CALL),
    ("call_audio/transcript.rs", 1, WITH_A_CALL),
    ("db/pre_update/folder.rs", 1, TAKES_A_PASS),
    (
        "db/snapshot.rs",
        1,
        "the next start answers a backup that still asks",
    ),
    ("discord/gateway/audit_feed.rs", 1, WITH_A_CONNECTION),
    (
        "discord/import.rs",
        3,
        "a start connects, listens and tidies again",
    ),
    (
        "discord/import/banner.rs",
        1,
        "waits for the next try; the look itself is counted",
    ),
    ("discord/import/counts.rs", 1, LOSES_NOTHING),
    (
        "discord/import/emoji.rs",
        1,
        "waits for the hour; the look itself is counted",
    ),
    ("discord/import/expire.rs", 1, TAKES_A_PASS),
    ("discord/import/names.rs", 1, LOSES_NOTHING),
    ("discord/import/resume.rs", 1, "a start tries again"),
    ("discord/import/slack.rs", 1, "a start reads the file again"),
    ("discord/link.rs", 3, "a start begins and listens again"),
    ("discord/link/hosted.rs", 1, "a start looks again"),
    ("discord/link/resume.rs", 1, "a start tries again"),
    (
        "discord/link/start.rs",
        2,
        "`Links::keeps_awake` says while it may not be cut",
    ),
    ("discord/voice.rs", 1, WITH_A_CALL),
    ("export/mod.rs", 1, "inside the export's own counted task"),
    ("export/sweep.rs", 1, TAKES_A_PASS),
    ("http/connector_host/client.rs", 1, LOSES_NOTHING),
    ("http/connector_host/monitor.rs", 1, TAKES_A_PASS),
    ("http/get_app.rs", 1, LOSES_NOTHING),
    ("http/link_preview.rs", 1, LOSES_NOTHING),
    ("http/linked_services.rs", 1, LOSES_NOTHING),
    ("http/module_events.rs", 2, "its queues are asked for"),
    ("http/portal_link.rs", 1, LOSES_NOTHING),
    (
        "http/presence/heartbeat.rs",
        1,
        "kept for as long as it runs",
    ),
    ("http/server_logs.rs", 1, WITH_A_CONNECTION),
    ("http/steam_presence.rs", 1, TAKES_A_PASS),
    ("http/upload_drain.rs", 1, WITH_A_CONNECTION),
    ("http/voice/voice_access.rs", 1, WITH_A_CALL),
    ("http/web_relay/registry/host.rs", 1, WITH_A_CONNECTION),
    ("http/web_relay/registry/seats.rs", 1, WITH_A_CONNECTION),
    ("http/ws/parked.rs", 1, "names itself while it waits"),
    ("http/ws/signals.rs", 1, "counts itself"),
    ("http/ws/signals_screen_annotation.rs", 1, WITH_A_CONNECTION),
    ("http/ws/standing_watch.rs", 1, WITH_A_CONNECTION),
    ("hub/voice_nudge.rs", 1, WITH_A_CALL),
    ("lib.rs", 1, LOSES_NOTHING),
    ("logging.rs", 1, "only counts lines"),
    ("media/second_files.rs", 1, TAKES_A_PASS),
    ("private_files.rs", 1, TAKES_A_PASS),
    ("push/outbox.rs", 1, TAKES_A_PASS),
    ("push/registration.rs", 1, "counts itself while it asks"),
    ("serve.rs", 1, "counts as an open connection"),
    (
        "store/export_rows.rs",
        1,
        "inside the export's own counted task",
    ),
    (
        "store/log_folding.rs",
        1,
        "closing the store waits for it, and a later write folds the log",
    ),
    ("tts.rs", 1, WITH_A_CALL),
    ("sweeps/schedule.rs", 1, TAKES_A_PASS),
    ("sweeps/when_due.rs", 1, TAKES_A_PASS),
    ("video_sizes.rs", 1, TAKES_A_PASS),
];

/// Where counting itself and the way into sleep live, and the boxed spawn that only passes a task on.
const OF_THE_SLEEP: [&str; 3] = ["blocking.rs", "sleep/control.rs", "sleep/work.rs"];

/// The ways a task outlives the code that started it; one in a `JoinSet` ends with its owner.
const STARTS: [&str; 5] = [
    "tokio::spawn(",
    "detached(",
    "runtime.spawn(",
    "handle.spawn(",
    "current().spawn(",
];

/// The code before the tests written into the file; tests in a file of their own are only named.
fn shipped(code: &str) -> &str {
    code.match_indices("#[cfg(test)]\nmod ")
        .find(|(at, start)| {
            let name = &code[at + start.len()..];
            name.find(['{', ';'])
                .is_some_and(|end| name[end..].starts_with('{'))
        })
        .map_or(code, |(at, _)| &code[..at])
}

/// Calls of `call` as a whole name, so `publish_detached(` is not one of `detached(`.
fn starts(code: &str, call: &str) -> usize {
    let part_of_a_name = |c: char| c.is_alphanumeric() || c == '_';
    let found = code.match_indices(call);
    found
        .filter(|(at, _)| !code[..*at].ends_with(part_of_a_name))
        .count()
}

#[test]
fn a_task_started_past_the_counter_is_one_that_may_be_cut() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut found = BTreeMap::new();
    for path in rust_files_under(&src) {
        let relative = path.strip_prefix(&src).unwrap().to_string_lossy();
        if relative.contains("tests") || OF_THE_SLEEP.contains(&&*relative) {
            continue;
        }
        let code = code_only(&std::fs::read_to_string(&path).unwrap());
        let code = shipped(&code);
        let count: usize = STARTS.iter().map(|call| starts(code, call)).sum();
        if count > 0 {
            found.insert(relative.into_owned(), count);
        }
    }
    let allowed: BTreeMap<String, usize> = MAY_BE_CUT
        .iter()
        .map(|(file, count, _)| ((*file).to_owned(), *count))
        .collect();
    assert_eq!(
        found, allowed,
        "a task that would lose something when the server falls asleep belongs in \
         `sleep::work::spawn`; one that may be cut belongs in this list, with why"
    );
}
