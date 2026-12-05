// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Source gate for sealed blobs: under `src/media`, only the blob store and the writers built on
//! it open, create or read files, so no blob is read or written around the sealing format.

use std::path::Path;

use crate::support;
use support::{code_only, rust_files_under};

/// The files that may touch blob bytes directly, relative to `src/media`.
const ALLOWED: [&str; 11] = [
    "blob_io.rs",
    "blob_store.rs",
    "blob_writer.rs",
    "content_place.rs",
    "durable.rs",
    "stream.rs",
    "upload_session.rs",
    "upload_session/disk.rs",
    "upload_session/migrate.rs",
    "upload_session/open.rs",
    "upload_session/sealed.rs",
];

const RAW_ACCESS: [&str; 9] = [
    "File::open(",
    "File::create(",
    "File::options(",
    "OpenOptions::new(",
    "fs::read(",
    "fs::write(",
    "fs::read_to_string(",
    "fs::copy(",
    "fs::rename(",
];

/// The code before the file's tests, which live at its end.
fn shipped(code: &str) -> &str {
    code.find("#[cfg(test)]").map_or(code, |at| &code[..at])
}

#[test]
fn only_the_blob_store_touches_blob_bytes_under_the_media_root() {
    let media = Path::new(env!("CARGO_MANIFEST_DIR")).join("src/media");
    let mut offenders = Vec::new();
    for path in rust_files_under(&media) {
        let relative = path
            .strip_prefix(&media)
            .unwrap()
            .to_string_lossy()
            .into_owned();
        if relative.contains("tests") || ALLOWED.contains(&relative.as_str()) {
            continue;
        }
        let code = code_only(&std::fs::read_to_string(&path).unwrap());
        for call in RAW_ACCESS {
            if shipped(&code).contains(call) {
                offenders.push(format!("{relative}: {call}"));
            }
        }
    }
    assert!(
        offenders.is_empty(),
        "read and write blobs through media::blob_store, not directly: {offenders:?}"
    );
}

#[test]
fn the_gate_sees_a_raw_open_it_is_meant_to_refuse() {
    let code = code_only("fn f() { let _ = std::fs::File::open(path); } // fs::read(");
    assert!(shipped(&code).contains("File::open("));
    assert!(
        !shipped(&code).contains("fs::read("),
        "comments are scrubbed"
    );
}
