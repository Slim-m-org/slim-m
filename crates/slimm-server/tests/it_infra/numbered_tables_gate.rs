// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every table whose rows bots know by a number, and who chooses the id the number comes from.
//!
//! A client that may choose it could spell the number of another row. So an insert into such a
//! table calls `settle_number` in the same transaction, or is listed as making the id itself.
//! A table new to `range_sql` in `store/discord/ids.rs` fails here until it is named.

use std::collections::BTreeSet;
use std::path::Path;

use crate::support;

/// Tables whose id a client may choose.
const CHOSEN: [&str; 4] = ["channel_categories", "channels", "messages", "roles"];

/// Tables whose id only ever comes from the server, and what makes it.
const MADE_HERE: [(&str, &str); 5] = [
    ("custom_emoji", "the upload and the bulk import"),
    ("discord_commands", "the registration of a command"),
    (
        "soundboard_clips",
        "the upload and the clips a Space starts with",
    ),
    ("users", "every way an account is made"),
    ("webhooks", "the webhook with its first token"),
];

/// Inserts into a table of the first kind that make the id themselves.
const MAKES_ITS_OWN: [(&str, &str, &str); 7] = [
    ("store/bootstrap.rs", "claim_in", "channels"),
    ("store/bootstrap.rs", "claim_in", "roles"),
    ("store/dms.rs", "open_dm", "channels"),
    ("store/roles/role_bots.rs", "ensure_bots_role", "roles"),
    ("store/roles/role_bots.rs", "insert_managed_role", "roles"),
    ("store/threads.rs", "open_thread", "channels"),
    ("store/voice_rooms.rs", "open_voice_room", "channels"),
];

/// The helper for one row, and the one of the import for a page of them.
const SETTLES: [&str; 2] = ["settle_number(", "settle_numbers("];

struct Insert {
    file: String,
    function: String,
    code: String,
}

/// Every place outside unit tests that names `INTO <table>` in a statement.
fn inserts(src: &Path, table: &str) -> Vec<Insert> {
    let mut found = Vec::new();
    for path in support::rust_files_under(src) {
        let raw = std::fs::read_to_string(&path).expect("read source");
        let code = support::code_only(&raw);
        let tests_from = code.find("#[cfg(test)]\nmod ").unwrap_or(code.len());
        let file = path.strip_prefix(src).unwrap().to_string_lossy();
        let wanted = format!("INTO {table}");
        for (at, words) in raw[..tests_from].match_indices(&wanted) {
            let next = raw[at + words.len()..].chars().next();
            if next.is_some_and(support::is_ident) || support::in_comment(&raw, at) {
                continue;
            }
            let (function, _, code) = support::function_around(&raw, &code, at);
            found.push(Insert {
                file: file.clone().into_owned(),
                function,
                code,
            });
        }
    }
    found
}

#[test]
fn an_insert_with_a_chosen_id_settles_its_number() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut own = BTreeSet::new();
    for table in CHOSEN {
        let mut settled = 0;
        for insert in inserts(&src, table) {
            let site = format!("{}::{} into {table}", insert.file, insert.function);
            let listed = MAKES_ITS_OWN.iter().find(|(file, function, of)| {
                *file == insert.file && *function == insert.function && *of == table
            });
            if let Some(listed) = listed {
                assert!(
                    ["generate()", "now_v7()"]
                        .iter()
                        .any(|made| insert.code.contains(made)),
                    "{site} no longer makes the id itself; call settle_number"
                );
                own.insert(listed);
                continue;
            }
            assert!(
                SETTLES.iter().any(|call| insert.code.contains(call)),
                "{site}: call settle_number in the same transaction"
            );
            settled += 1;
        }
        assert!(settled > 0, "no insert into {table} takes a chosen id");
    }
    assert_eq!(
        own.len(),
        MAKES_ITS_OWN.len(),
        "one is listed that no longer inserts; these do: {own:?}"
    );
}

#[test]
fn every_table_with_numbers_says_who_chooses_the_id() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("src/store/discord/ids.rs");
    let raw = std::fs::read_to_string(path).unwrap();
    let code = support::code_only(&raw);
    let at = code.find("fn range_sql(").unwrap() + "fn range_sql(".len();
    let (_, body, _) = support::function_around(&raw, &code, at);
    let read: BTreeSet<&str> = body
        .split("FROM ")
        .skip(1)
        .filter_map(|rest| rest.split(|c| !support::is_ident(c)).next())
        .collect();
    let named: BTreeSet<&str> = MADE_HERE
        .iter()
        .map(|(table, _)| *table)
        .chain(CHOSEN)
        .collect();
    assert_eq!(read, named);
}
