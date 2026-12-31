// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every write that changes what a client shows of a message files an op, or is
//! classified here with the reason it needs none. A new writer that does neither fails.

use std::path::Path;

use crate::support;

/// SQL that changes synced message state.
const WRITES: [&str; 4] = [
    "UPDATE messages SET",
    "DELETE FROM messages",
    "UPDATE message_forwards",
    "DELETE FROM message_forwards",
];

/// A function that writes message state without filing an op, and why that is fine.
const NO_OP_NEEDED: [(&str, &str, &str); 11] = [
    (
        "store/account_deletion/bounded.rs",
        "clear_message_authorship",
        "the author is never on the wire, and the content stays as it was",
    ),
    (
        "store/account_deletion/bounded.rs",
        "clear_authored_content",
        "a forward's origin author id is never on the wire either",
    ),
    (
        "store/discord_import/blocks.rs",
        "empty_deleted_messages_of",
        "only messages that are deleted already, which nobody is shown",
    ),
    (
        "store/discord_import/claims.rs",
        "move_claimed_messages",
        "the old author stays an alias of the new one, so a cached row names the same person",
    ),
    (
        "store/discord_import/pages.rs",
        "link_replies",
        "history that is still being copied; whoever reads it early sees the quote when they read it again",
    ),
    (
        "store/discord_import/forwards.rs",
        "link",
        "a copied forward has its words already; it only learns which message they are from",
    ),
    (
        "store/discord_link/inbound.rs",
        "answer_ours",
        "in the transaction that adds the message, before anybody is told of it",
    ),
    (
        "store/discord_import/repair.rs",
        "delete_discord_message",
        "a copied forward keeps its words and only loses the link to a message that is gone",
    ),
    (
        "store/discord_import/removal.rs",
        "clear",
        "the channel is deleted already and the messages are deleted for good, their ops with them",
    ),
    (
        "store/discord_import/leftovers.rs",
        "forget_copied_people",
        "only the author of messages that are deleted already",
    ),
    (
        "store/messages/send_command.rs",
        "send_command",
        "stored already deleted, and nobody but its author ever heard of it",
    ),
];

struct Site {
    file: String,
    function: String,
    body: String,
    code: String,
}

/// A call in real code, or the SQL literal; a comment that merely names `insert_message_op(` is neither.
fn files_an_op(code: &str, raw: &str) -> bool {
    code.contains("insert_message_op(") || raw.contains("INSERT INTO message_ops")
}

fn write_sites(src: &Path) -> Vec<Site> {
    let mut sites = Vec::new();
    for path in support::rust_files_under(&src.join("store")) {
        let raw = std::fs::read_to_string(&path).expect("read source");
        let code = support::code_only(&raw);
        let file = path
            .strip_prefix(src)
            .unwrap()
            .to_string_lossy()
            .into_owned();
        for write in WRITES {
            for (at, _) in raw.match_indices(write) {
                if support::in_comment(&raw, at) {
                    continue;
                }
                let (function, body, code_body) = support::function_around(&raw, &code, at);
                sites.push(Site {
                    file: file.clone(),
                    function,
                    body,
                    code: code_body,
                });
            }
        }
    }
    sites
}

#[test]
fn every_message_write_files_an_op_or_is_classified() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let sites = write_sites(&src);
    assert!(
        sites.len() >= 6,
        "the scan found only {} writes",
        sites.len()
    );
    let unclassified: Vec<String> = sites
        .iter()
        .filter(|site| {
            let files_op = files_an_op(&site.code, &site.body);
            let allowed = NO_OP_NEEDED
                .iter()
                .any(|(file, function, _)| *file == site.file && *function == site.function);
            !files_op && !allowed
        })
        .map(|site| format!("{}::{}", site.file, site.function))
        .collect();
    assert!(
        unclassified.is_empty(),
        "these write message state without filing an op; file one or classify them in NO_OP_NEEDED: {unclassified:?}"
    );
}

#[test]
fn the_classified_writers_still_exist() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let sites = write_sites(&src);
    for (file, function, _) in NO_OP_NEEDED {
        assert!(
            sites
                .iter()
                .any(|site| site.file == file && site.function == function),
            "{file}::{function} no longer writes message state; drop it from NO_OP_NEEDED"
        );
    }
}

#[test]
fn a_comment_naming_the_op_call_does_not_count_as_filing_one() {
    let raw = "fn w() {\n    // no insert_message_op( needed\n    sqlx::query(\"UPDATE messages SET x\");\n}";
    assert!(!files_an_op(&support::code_only(raw), raw));
    let real = "fn w() {\n    insert_message_op(&mut tx);\n}";
    assert!(files_an_op(&support::code_only(real), real));
}
