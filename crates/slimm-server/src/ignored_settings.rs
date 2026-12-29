// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A setting with a value the server cannot use is passed over, on purpose: refusing to start
//! would keep a server with an old typo from coming back after an update. It is named in the log
//! instead. Values are never written there, because some of these are secrets.

use std::collections::HashMap;

/// Switches that only one word turns on.
const SWITCHES: [(&str, &str); 3] = [
    ("SLIMM_DATA_KEY_ALLOW_NEW", "1"),
    ("SLIMM_KEEP_DB_COPIES", "1"),
    ("SLIMM_CRASH_DUMPS", "on"),
];

/// Settings that do nothing until all of them are there.
const GROUPS: [&[&str]; 3] = [
    &[
        "SLIMM_DISCORD_CLIENT_ID",
        "SLIMM_DISCORD_CLIENT_SECRET",
        "SLIMM_DISCORD_REDIRECT_URI",
    ],
    &[
        "SLIMM_SLACK_CLIENT_ID",
        "SLIMM_SLACK_CLIENT_SECRET",
        "SLIMM_SLACK_REDIRECT_URI",
    ],
    &["SLIMM_STEAM_API_KEY", "SLIMM_STEAM_REDIRECT_URI"],
];

/// Writes one warning for each setting this process was started with and will not act on.
pub(crate) fn warn() {
    let vars = std::env::vars_os().filter_map(|(name, value)| {
        let name = name.into_string().ok()?;
        Some((name, value.into_string().ok()?))
    });
    for (name, why) in ignored(&vars.collect()) {
        tracing::warn!(setting = name, "{name} is ignored: {why}");
    }
}

fn ignored(vars: &HashMap<String, String>) -> Vec<(&'static str, String)> {
    let set = |name: &str| {
        vars.get(name)
            .map(|value| value.trim())
            .filter(|value| !value.is_empty())
    };
    let mut found = Vec::new();
    let version = "SLIMM_MIN_CLIENT_VERSION";
    if set(version).is_some_and(|value| !is_release(value)) {
        found.push((version, "it is not written as X.Y.Z".to_owned()));
    }
    let memory = "SLIMM_MEMORY_LIMIT_BYTES";
    if set(memory).is_some_and(|value| value.parse::<u64>().is_err()) {
        found.push((memory, "it is not a number of bytes".to_owned()));
    }
    for (name, on) in SWITCHES {
        if set(name).is_some_and(|value| ![on, "0", "off", "false"].contains(&value)) {
            found.push((name, format!("only {on} turns it on")));
        }
    }
    for group in GROUPS {
        // A redirect address on its own is how a hosted server is set up.
        let is_begun = group[..group.len() - 1].iter().any(|n| set(n).is_some());
        let missing: Vec<&str> = group.iter().copied().filter(|n| set(n).is_none()).collect();
        if is_begun && !missing.is_empty() {
            let why = format!("{} is not set", missing.join(" and "));
            let first = group.iter().copied().find(|n| set(n).is_some());
            found.extend(first.map(|name| (name, why)));
        }
    }
    found
}

/// The form the app compares versions in (`client_floor.dart`).
fn is_release(value: &str) -> bool {
    let parts: Vec<&str> = value.split('.').collect();
    parts.len() == 3 && parts.iter().all(|part| part.parse::<u64>().is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(vars: &[(&str, &str)]) -> Vec<&'static str> {
        let vars = vars
            .iter()
            .map(|(n, v)| ((*n).to_owned(), (*v).to_owned()))
            .collect();
        ignored(&vars).into_iter().map(|(name, _)| name).collect()
    }

    #[test]
    fn a_setting_the_server_passes_over_is_named() {
        for wrong in [
            ("SLIMM_MIN_CLIENT_VERSION", "v0.170.0"),
            ("SLIMM_MEMORY_LIMIT_BYTES", "512M"),
            ("SLIMM_DATA_KEY_ALLOW_NEW", "true"),
            ("SLIMM_KEEP_DB_COPIES", "yes"),
            ("SLIMM_CRASH_DUMPS", "1"),
            ("SLIMM_SLACK_CLIENT_ID", "abc"),
            ("SLIMM_STEAM_API_KEY", "abc"),
        ] {
            assert_eq!(names(&[wrong]), vec![wrong.0], "{wrong:?}");
        }
    }

    #[test]
    fn a_setting_the_server_acts_on_is_not() {
        assert!(
            names(&[
                ("SLIMM_MIN_CLIENT_VERSION", "0.170.0"),
                ("SLIMM_MEMORY_LIMIT_BYTES", "536870912"),
                ("SLIMM_DATA_KEY_ALLOW_NEW", "1"),
                ("SLIMM_CRASH_DUMPS", "off"),
                ("SLIMM_STEAM_API_KEY", "abc"),
                ("SLIMM_STEAM_REDIRECT_URI", "https://example.test/back"),
                ("SLIMM_DISCORD_REDIRECT_URI", "https://example.test/back"),
                ("SLIMM_SLACK_CLIENT_ID", "  "),
            ])
            .is_empty()
        );
    }
}
