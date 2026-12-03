// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Source gate for the sealed identity seed: one reader of the seed, and one list of the purposes
//! keys are derived for, which the sealing test iterates.

use std::collections::BTreeSet;
use std::path::Path;

use crate::support;
use support::{code_only, rust_files_under};

fn read(path: &str) -> String {
    std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join(path)).unwrap()
}

/// The `NAME`s of `pub const NAME: &[u8]` declared in `module`, and the names listed in `ALL`.
fn purposes(identity_code: &str) -> (BTreeSet<String>, BTreeSet<String>) {
    let module = &identity_code[identity_code
        .find("pub mod purpose")
        .expect("purpose module")..];
    let module = &module[..module.find("\n}").expect("module end")];
    let declared = module
        .lines()
        .filter_map(|line| line.trim().strip_prefix("pub const "))
        .filter(|rest| rest.contains(": &[u8]"))
        .map(|rest| rest.split(':').next().unwrap().to_owned())
        .collect();
    let list = &module[module.find("pub const ALL").expect("ALL list")..];
    let body = list.find("= [").expect("list body") + 3;
    let list = &list[body..body + list[body..].find("];").expect("list end")];
    let listed = list
        .split(',')
        .map(|name| name.trim().to_owned())
        .filter(|name| !name.is_empty())
        .collect();
    (declared, listed)
}

#[test]
fn the_purpose_list_holds_every_purpose_and_the_store_uses_each_one() {
    let identity = code_only(&read("src/identity.rs"));
    let (declared, listed) = purposes(&identity);
    assert_eq!(declared, listed, "ALL must list every purpose constant");
    assert_eq!(
        declared.len(),
        4,
        "a new purpose is a deliberate edit of this gate"
    );

    let store = code_only(&read("src/store/deployment_identity.rs"));
    let used: BTreeSet<String> = store
        .split("purpose::")
        .skip(1)
        .map(|rest| {
            rest.chars()
                .take_while(|c| c.is_ascii_uppercase() || *c == '_')
                .collect()
        })
        .collect();
    assert_eq!(
        used, declared,
        "every purpose is derived from, and nothing else"
    );
    assert_eq!(
        store.matches("derived_key(").count(),
        1,
        "every derivation goes through Store::derive"
    );
}

#[test]
fn only_the_seed_module_reads_the_seed() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    for path in rust_files_under(&src) {
        let relative = path
            .strip_prefix(&src)
            .unwrap()
            .to_string_lossy()
            .into_owned();
        let text = std::fs::read_to_string(&path).unwrap();
        let allowed = relative == "identity.rs" || relative == "identity/seed.rs";
        assert!(
            allowed || !text.contains("secret_key"),
            "{relative} touches the identity seed; read it through identity::seed::read_seed"
        );
        let code = code_only(&text);
        if relative != "identity.rs" && relative != "store/deployment_identity.rs" {
            assert!(
                !code.contains("derived_key(") && !code.contains("sign_proof("),
                "{relative} derives or signs outside the identity module and the store"
            );
        }
    }
    let identity = read("src/identity.rs");
    assert!(
        !identity.contains("SELECT secret_key"),
        "identity.rs reads the seed itself"
    );
    let seed = read("src/identity/seed.rs");
    assert_eq!(
        seed.matches("SELECT secret_key, secret_key_sealed").count(),
        2,
        "read_seed and seal are the only readers"
    );
}
