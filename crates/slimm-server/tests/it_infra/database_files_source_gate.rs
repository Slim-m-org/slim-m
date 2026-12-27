// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Source gate: closing any descriptor of a database that this process has open drops every lock
//! SQLite holds on it, and another SQLite program can then take the write-ahead log away
//! (decision 0157). So each place that opens a file itself is counted here, and a new one has to
//! be a file that is never an open database.
//!
//! `src/media` has a gate of its own (`blob_store_source_gate`).

use std::path::Path;

use crate::support::{code_only, rust_files_under};

/// `state_of` is among them because it opens the file it is asked about.
const RAW_OPENS: [&str; 9] = [
    "File::open(",
    "File::create(",
    "File::create_new(",
    "File::options(",
    "OpenOptions::new(",
    "fs::read(",
    "fs::read_to_string(",
    "fs::copy(",
    "state_of(",
];

/// Files of its own kind, never a database.
const NO_DATABASE: &str = "no database";
/// Runs before the server opens the database, or in a command of its own.
const BEFORE_OPENING: &str = "before anything has it open";
/// A copy under another name, or the folder.
const COPY: &str = "a copy or a folder";
/// Made under a name that SQLite does not know, and closed before it gets the real one.
const NEW_NAME: &str = "closed before it has its name";
/// Runs in the copier, which has no SQLite.
const COPIER: &str = "another process";
/// Reads the open database for a copy of it, and never closes what it opened; its log holds no locks.
const NEVER_CLOSED: &str = "never closed";

const KNOWN: [(&str, usize, &str); 49] = [
    ("src/call_audio/commands/benchmark.rs", 1, NO_DATABASE),
    ("src/admin_alerts/backup_status.rs", 1, NO_DATABASE),
    (
        "src/call_audio/commands/moderation/measured.rs",
        1,
        NO_DATABASE,
    ),
    ("src/capacity/host.rs", 1, NO_DATABASE),
    ("src/crash_dumps.rs", 1, NO_DATABASE),
    ("src/damaged_cli.rs", 1, NO_DATABASE),
    ("src/data_key.rs", 3, NO_DATABASE),
    ("src/data_key/source.rs", 2, NO_DATABASE),
    ("src/data_key_cli.rs", 2, BEFORE_OPENING),
    ("src/database_cli.rs", 1, NO_DATABASE),
    ("src/db.rs", 3, BEFORE_OPENING),
    ("src/db/cipher.rs", 2, BEFORE_OPENING),
    ("src/db/index_file.rs", 1, NEW_NAME),
    ("src/db/key_change.rs", 3, BEFORE_OPENING),
    ("src/db/leftovers.rs", 2, COPY),
    ("src/db/moving.rs", 1, BEFORE_OPENING),
    ("src/db/pre_update.rs", 3, COPY),
    ("src/db/pre_update/folder.rs", 4, COPY),
    ("src/db/pre_update/pages.rs", 2, NEVER_CLOSED),
    ("src/db/rewrite.rs", 5, COPY),
    ("src/db/sealing.rs", 8, BEFORE_OPENING),
    ("src/db/second_place.rs", 3, COPY),
    ("src/db/snapshot.rs", 2, COPY),
    ("src/discord/import/slack.rs", 1, NO_DATABASE),
    ("src/discord/view/voice.rs", 2, NO_DATABASE),
    ("src/emoji/import.rs", 1, NO_DATABASE),
    ("src/http/dock/fetch.rs", 1, NO_DATABASE),
    ("src/http/server_logs.rs", 1, NO_DATABASE),
    ("src/hub/memory_guard.rs", 5, NO_DATABASE),
    ("src/logging/files.rs", 1, NO_DATABASE),
    ("src/logging/recent.rs", 2, NO_DATABASE),
    ("src/logging/sink.rs", 1, NO_DATABASE),
    ("src/module_runtime/data_file.rs", 2, COPY),
    ("src/moving/arrive.rs", 4, NO_DATABASE),
    ("src/moving/intake.rs", 5, BEFORE_OPENING),
    ("src/moving/out.rs", 1, NO_DATABASE),
    ("src/moving/pack.rs", 2, COPY),
    ("src/net_guard/lan/linux.rs", 2, NO_DATABASE),
    ("src/process_metrics.rs", 1, NO_DATABASE),
    ("src/sleep/listening.rs", 1, NO_DATABASE),
    ("src/sleep/memory.rs", 1, NO_DATABASE),
    ("src/sleep/note.rs", 3, NO_DATABASE),
    ("src/store/sealed_pictures.rs", 1, NO_DATABASE),
    ("../log-copy/src/copy/databases.rs", 12, COPIER),
    ("../log-copy/src/copy/journal.rs", 4, COPIER),
    ("../log-copy/src/fetch.rs", 2, COPY),
    ("../log-copy/src/files.rs", 2, NO_DATABASE),
    ("../log-copy/src/notes.rs", 15, BEFORE_OPENING),
    ("../log-copy/src/space/files.rs", 3, BEFORE_OPENING),
];

/// The code before the file's tests, which live at its end.
fn shipped(code: &str) -> &str {
    code.find("#[cfg(test)]").map_or(code, |at| &code[..at])
}

fn raw_opens(source: &str) -> usize {
    let code = code_only(source);
    let count = |call: &&str| shipped(&code).matches(*call).count();
    RAW_OPENS.iter().map(count).sum()
}

#[test]
fn nobody_opens_a_database_beside_sqlite() {
    let here = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut found = Vec::new();
    for root in ["src", "../log-copy/src", "../log-core/src"] {
        for path in rust_files_under(&here.join(root)) {
            let name = path.strip_prefix(here).unwrap_or(&path);
            let name = name.to_string_lossy().replace('\\', "/");
            let count = raw_opens(&std::fs::read_to_string(&path).unwrap());
            if count > 0 && !name.starts_with("src/media/") && !name.contains("test") {
                found.push((name, count));
            }
        }
    }
    found.sort();
    let mut known: Vec<_> = KNOWN
        .iter()
        .map(|(name, count, _)| ((*name).to_owned(), *count))
        .collect();
    known.sort();
    let new: Vec<_> = found.iter().filter(|it| !known.contains(it)).collect();
    let gone: Vec<_> = known.iter().filter(|it| !found.contains(it)).collect();
    assert!(
        new.is_empty() && gone.is_empty(),
        "opened by hand: {new:?}, listed: {gone:?}. Closing a file drops SQLite's locks on it: ask \
         the pool or SQLite's own file layer about a database, and count any other file here"
    );
}

#[test]
fn the_gate_sees_an_open_and_no_comment() {
    let code = "fn f() { let _ = std::fs::File::open(path); state_of(path); } // fs::read(";
    assert_eq!(raw_opens(code), 2);
}
