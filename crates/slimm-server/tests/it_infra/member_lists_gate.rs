// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever waits to be let in is on no list and in no count. A query that goes through all accounts,
//! or through everybody with a role, leaves them out (`held_members`) or stands here with the reason why not.

use std::collections::BTreeMap;
use std::path::Path;

use crate::support::{code_only, in_comment, rust_files_under};

/// How many such queries a file has that keep whoever waits, and why each may.
const KEPT: &[(&str, usize, &str)] = &[
    ("one_task.rs", 1, "whether the server was ever used"),
    (
        "one_task/trial.rs",
        1,
        "a trial run of the server on itself",
    ),
    (
        "store/account_deletion/closing.rs",
        1,
        "whether anybody is left",
    ),
    (
        "store/account_deletion/bot_role.rs",
        1,
        "whether a role is held",
    ),
    (
        "store/admin_alerts.rs",
        2,
        "narrowed by rights, and who waits has none",
    ),
    (
        "store/admin_audit_search.rs",
        1,
        "the moderators' own record names them",
    ),
    ("store/bot_prefix.rs", 1, "bots only, which never wait"),
    ("store/bots.rs", 2, "bots only, which never wait"),
    (
        "store/channels/channel_notification_prefs.rs",
        1,
        "for ids it is given",
    ),
    (
        "store/deployment_identity.rs",
        1,
        "whether anybody is there",
    ),
    ("store/discord/ids.rs", 1, "turns a number into an id"),
    ("store/discord/use_of_it.rs", 1, "whether there are bots"),
    (
        "store/discord_import/claim_rules.rs",
        1,
        "deleted accounts only",
    ),
    (
        "store/discord_import/leftovers.rs",
        2,
        "whether a role is held; copied people",
    ),
    (
        "store/discord_import/meant.rs",
        1,
        "for ids it is given, and who waits is behind none",
    ),
    (
        "store/discord_import/own_words.rs",
        3,
        "whether anybody ever was here or wrote, those who wait as well",
    ),
    ("store/discord_import/rules.rs", 1, "whether a role is held"),
    (
        "store/discord_import/structure.rs",
        1,
        "whether anybody is there",
    ),
    (
        "store/export_space.rs",
        2,
        "the owner's own copy of everything",
    ),
    ("store/join_checks/email.rs", 1, "deleted accounts only"),
    (
        "store/join_checks/requests.rs",
        1,
        "for whoever lets people in",
    ),
    ("store/join_checks/settling.rs", 1, "for ids it is given"),
    (
        "store/messages/message_repost_authors.rs",
        1,
        "deleted accounts only",
    ),
    (
        "store/moved_counts.rs",
        1,
        "how many accounts a move carries",
    ),
    ("store/names_of_others.rs", 1, "a taken name is taken"),
    ("store/permissions/crowd.rs", 1, "for ids it is given"),
    ("store/presence.rs", 1, "for ids it is given"),
    ("store/push.rs", 1, "one device's own account"),
    ("store/recovery.rs", 2, "one code's own account"),
    ("store/roles.rs", 1, "narrowed by who sees the channel"),
    ("store/roles/role_bots.rs", 1, "deletes a role"),
    ("store/roles/role_hoist.rs", 1, "for ids it is given"),
    ("store/roles/role_members.rs", 1, "for ids it is given"),
    (
        "store/trial_accounts.rs",
        1,
        "whether a role is held by a trial",
    ),
    ("store/users.rs", 2, "for ids or names it is given"),
];

/// The string literal around byte `at`: everything the scrubber blanked on both sides.
fn statement<'a>(raw: &'a str, code: &str, at: usize) -> &'a str {
    let is_code = |c: char| !c.is_whitespace();
    let start = code[..at].rfind(is_code).map_or(0, |i| i + 1);
    let end = code[at..].find(is_code).map_or(raw.len(), |i| at + i);
    &raw[start..end]
}

/// Queries in `raw` that go through accounts and say nothing about whoever waits.
fn undecided(source: &str) -> Vec<String> {
    const OF_ONE: [&str; 5] = [
        " ID = ?",
        ".ID = ?",
        "(ID = ?",
        "USER_ID = ?",
        "(USERNAME) = ",
    ];
    let raw = &source.to_ascii_uppercase();
    let code = code_only(source);
    let mut found = Vec::new();
    for table in ["FROM USERS", "FROM MEMBER_ROLES"] {
        for (at, word) in raw.match_indices(table) {
            let after = &raw[at + word.len()..];
            let is_longer = after.starts_with(|c: char| c.is_alphanumeric() || c == '_');
            if is_longer || in_comment(raw, at) || !code[at..].starts_with(' ') {
                continue;
            }
            let whole = statement(raw, &code, at);
            let of_whom = &whole[at - (whole.as_ptr() as usize - raw.as_ptr() as usize)..];
            let is_of_one = OF_ONE.iter().any(|one| of_whom.contains(one));
            let is_decided = ["PENDING_MEMBERS", "HELD_MEMBERS"]
                .iter()
                .any(|t| whole.contains(t));
            if !is_of_one && !is_decided {
                found.push(whole.split_whitespace().collect::<Vec<_>>().join(" "));
            }
        }
    }
    found
}

#[test]
fn every_list_of_accounts_decides_about_those_who_wait() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut kept: BTreeMap<&str, usize> = KEPT.iter().map(|(file, n, _)| (*file, *n)).collect();
    let mut wrong = Vec::new();
    for file in rust_files_under(&src) {
        let name = file.strip_prefix(&src).unwrap().to_string_lossy();
        if name.ends_with("tests.rs") {
            continue;
        }
        let found = undecided(&std::fs::read_to_string(&file).unwrap());
        let expected = kept.remove(name.as_ref()).unwrap_or(0);
        if found.len() != expected {
            wrong.push(format!("{name}: {expected} listed, found {found:#?}"));
        }
    }
    let gone: Vec<_> = kept.keys().collect();
    assert!(gone.is_empty(), "take these files off the list: {gone:?}");
    assert!(
        wrong.is_empty(),
        "leave out whoever waits, or say in KEPT why not: {wrong:#?}"
    );
}

#[test]
fn the_check_knows_a_list_from_a_look_at_one() {
    let count = |sql: &str| undecided(&format!("fn f() {{ query!(r#\"{sql}\"#, id) }}")).len();
    assert_eq!(count("SELECT id FROM users WHERE is_bot = 0"), 1);
    assert_eq!(count("SELECT 1 FROM member_roles WHERE role_id = ?"), 1);
    assert_eq!(count("SELECT 1 FROM member_roles WHERE user_id = ?"), 0);
    assert_eq!(count("SELECT name FROM users WHERE id = ?"), 0);
    assert_eq!(count("SELECT 1 FROM users_away"), 0);
    assert_eq!(count("select id from users"), 1);
    let decided = "SELECT id FROM users u WHERE NOT EXISTS
        (SELECT 1 FROM held_members h WHERE h.user_id = u.id)";
    assert_eq!(count(decided), 0);
    assert!(undecided("// SELECT id FROM users\nfn f() {}").is_empty());
}
